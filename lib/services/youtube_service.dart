import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:youtube_explode_dart/js_challenge.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;

/// Headless Android WebView solver for YouTube JS n/sig challenges (fallback path).
class AndroidWebViewEJSSolver extends BaseEJSSolver {
  final MethodChannel _channel;
  Future<void>? _initFuture;

  AndroidWebViewEJSSolver(this._channel);

  Future<void> _ensureInitialized() {
    return _initFuture ??= () async {
      final modules = await EJSBuilder.getJSModules();
      await _channel.invokeMethod('initJsSolver', {'initCode': modules});
    }();
  }

  @override
  Future<String> executeJavaScript(String jsCode) async {
    await _ensureInitialized();
    final res = await _channel.invokeMethod<String>(
      'evaluateJs',
      {'script': jsCode},
    );
    if (res == null || res.isEmpty) {
      throw Exception('Empty JS evaluation result from Android WebView');
    }
    return res;
  }
}

class DashTrackSpec {
  final int itag;
  final String url;
  final String mimeType; // e.g. video/mp4 or audio/mp4
  final String codecs; // e.g. avc1.640028 or mp4a.40.2
  final int bitrate;
  final int contentLength;
  final int initStart;
  final int initEnd;
  final int indexStart;
  final int indexEnd;
  final int? width;
  final int? height;
  final int? fps;
  final int? audioSampleRate;
  final String userAgent;

  const DashTrackSpec({
    required this.itag,
    required this.url,
    required this.mimeType,
    required this.codecs,
    required this.bitrate,
    required this.contentLength,
    required this.initStart,
    required this.initEnd,
    required this.indexStart,
    required this.indexEnd,
    required this.userAgent,
    this.width,
    this.height,
    this.fps,
    this.audioSampleRate,
  });
}

class ResolvedYoutubeStream {
  final String videoId;
  final String qualityLabel;
  final int height;
  final int durationMs;
  final DashTrackSpec? dashVideo;
  final DashTrackSpec? dashAudio;
  final String? hlsMasterUrl;
  final String? muxedUrl;
  final int? muxedContentLength;
  final String userAgent;
  final DateTime expiresAt;

  const ResolvedYoutubeStream({
    required this.videoId,
    required this.qualityLabel,
    required this.height,
    required this.durationMs,
    required this.userAgent,
    required this.expiresAt,
    this.dashVideo,
    this.dashAudio,
    this.hlsMasterUrl,
    this.muxedUrl,
    this.muxedContentLength,
  });

  bool get hasDash => dashVideo != null && dashAudio != null;
  bool get hasHls => hlsMasterUrl != null && hlsMasterUrl!.isNotEmpty;
  bool get hasMuxed => muxedUrl != null && muxedUrl!.isNotEmpty;
  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

class PreparedPlaybackSource {
  final Uri uri;
  final VideoFormat? formatHint;
  final String mode; // 'dash', 'hls', 'muxed'
  final String qualityLabel;

  const PreparedPlaybackSource({
    required this.uri,
    required this.formatHint,
    required this.mode,
    required this.qualityLabel,
  });
}

class _ProxySession {
  final ResolvedYoutubeStream stream;
  final int maxResolution;

  const _ProxySession({
    required this.stream,
    required this.maxResolution,
  });
}

class YoutubeStreamService {
  static const String _iosProducerUa =
      'com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';

  /// 2 MB bounded chunks avoid YouTube's open-range DASH throttling (30+ MB/s vs 0.48 MB/s).
  static const int _dashChunkSize = 2 * 1024 * 1024;

  final MethodChannel? _platformChannel;
  late final HttpClient _mediaHttpClient;
  late final yt.YoutubeHttpClient _ytHttpClient;
  yt.YoutubeExplode? _fallbackYt;
  AndroidWebViewEJSSolver? _webViewSolver;

  HttpServer? _proxyServer;
  int _proxyPort = 0;
  int _sessionCounter = 0;

  final LinkedHashMap<String, _ProxySession> _sessions =
      LinkedHashMap<String, _ProxySession>();
  final Map<String, ResolvedYoutubeStream> _streamCache = {};
  final Map<String, Future<ResolvedYoutubeStream?>> _inFlight = {};

  YoutubeStreamService({MethodChannel? platformChannel})
      : _platformChannel = platformChannel {
    _mediaHttpClient = HttpClient()
      ..badCertificateCallback = ((X509Certificate cert, String host, int port) => true)
      ..autoUncompress = false
      ..idleTimeout = const Duration(seconds: 30)
      ..connectionTimeout = const Duration(seconds: 10)
      ..maxConnectionsPerHost = 12;
    _ytHttpClient = yt.YoutubeHttpClient();
  }

  int get proxyPort => _proxyPort;

  /// Upgrades blurry YouTube thumbnail URLs (default.jpg / mqdefault.jpg) to crisp HQ.
  static String sharpenThumbnailUrl(String? rawUrl, {String? videoId}) {
    if ((rawUrl == null || rawUrl.isEmpty) && videoId != null && videoId.isNotEmpty) {
      return 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';
    }
    if (rawUrl == null || rawUrl.isEmpty) return '';
    return rawUrl
        .replaceAll('/default.jpg', '/hqdefault.jpg')
        .replaceAll('/mqdefault.jpg', '/hqdefault.jpg');
  }

  Future<void> startProxy() async {
    if (_proxyServer != null) return;
    _proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _proxyPort = _proxyServer!.port;
    _proxyServer!.listen(
      _handleProxyRequest,
      onError: (Object e) => debugPrint('Proxy server error: $e'),
      cancelOnError: false,
    );
  }

  void clearCacheForVideo(String videoId) {
    _streamCache.removeWhere((key, _) => key.startsWith('$videoId:'));
  }

  /// Resolves the sharpest playable stream (up to [maxResolution], default 1080p Full HD).
  Future<ResolvedYoutubeStream?> resolveStream(
    String videoId, {
    int maxResolution = 1080,
    bool forceRefresh = false,
  }) async {
    final cleanId = videoId.trim();
    if (cleanId.isEmpty) return null;
    if (maxResolution <= 0) maxResolution = 2160;
    final cacheKey = '$cleanId:$maxResolution';

    if (!forceRefresh) {
      final cached = _streamCache[cacheKey];
      if (cached != null && !cached.isExpired) {
        return cached;
      }
    } else {
      _streamCache.remove(cacheKey);
    }

    final existing = _inFlight[cacheKey];
    if (existing != null) return existing;

    final future = _doResolveStream(cleanId, maxResolution);
    _inFlight[cacheKey] = future;
    try {
      final resolved = await future;
      if (resolved != null) {
        _streamCache[cacheKey] = resolved;
      }
      return resolved;
    } finally {
      _inFlight.remove(cacheKey);
    }
  }

  Future<ResolvedYoutubeStream?> _doResolveStream(
    String videoId,
    int maxResolution,
  ) async {
    // Stage 1: Fast IOS_PRODUCER Innertube API (~200ms, H.264 1080p + AAC + HLS, no JS challenge)
    try {
      final fast = await _extractViaIosProducer(videoId, maxResolution)
          .timeout(const Duration(seconds: 10));
      if (fast != null) return fast;
    } catch (e) {
      debugPrint('IOS_PRODUCER extraction failed for $videoId: $e');
    }

    // Stage 2: Fallback multi-client YoutubeExplode (with Android WebView EJS solver when on Android)
    try {
      final fallback = await _extractViaFallbackExplode(videoId, maxResolution)
          .timeout(const Duration(seconds: 20));
      if (fallback != null) return fallback;
    } catch (e) {
      debugPrint('Fallback extraction failed for $videoId: $e');
    }

    return null;
  }

  Future<ResolvedYoutubeStream?> _extractViaIosProducer(
    String videoId,
    int maxResolution,
  ) async {
    final respStr = await _ytHttpClient.postString(
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
      body: {
        'context': {
          'client': {
            'clientName': 'IOS_PRODUCER',
            'clientVersion': '0.147.945',
            'deviceMake': 'Apple',
            'deviceModel': 'iPhone16,2',
            'userAgent': _iosProducerUa,
            'osName': 'iPhone',
            'osVersion': '18.3.2.22D82',
            'hl': 'vi',
            'gl': 'VN',
            'timeZone': 'Asia/Ho_Chi_Minh',
            'utcOffsetMinutes': 420,
          },
        },
        'videoId': videoId,
        'contentCheckOk': true,
        'racyCheckOk': true,
      },
      headers: const {
        'User-Agent': _iosProducerUa,
        'X-Youtube-Client-Name': '92',
        'X-Youtube-Client-Version': '0.147.945',
        'Content-Type': 'application/json',
      },
    );

    final root = jsonDecode(respStr) as Map<String, dynamic>;
    final status = root['playabilityStatus']?['status']?.toString();
    if (status != 'OK') {
      return null;
    }

    final streamingData = root['streamingData'] as Map<String, dynamic>?;
    if (streamingData == null) return null;

    final hlsUrl = streamingData['hlsManifestUrl']?.toString();
    final adaptiveList = (streamingData['adaptiveFormats'] as List?) ?? const [];
    final muxedList = (streamingData['formats'] as List?) ?? const [];

    final lengthSec =
        int.tryParse(root['videoDetails']?['lengthSeconds']?.toString() ?? '') ?? 0;
    int exactApproxMs = 0;

    final videoCandidates = <DashTrackSpec>[];
    final audioCandidates = <DashTrackSpec>[];

    for (final raw in adaptiveList) {
      if (raw is! Map<String, dynamic>) continue;
      final url = raw['url']?.toString();
      final mimeRaw = raw['mimeType']?.toString() ?? '';
      final initRange = raw['initRange'] as Map<String, dynamic>?;
      final indexRange = raw['indexRange'] as Map<String, dynamic>?;
      final clen = int.tryParse(raw['contentLength']?.toString() ?? '') ?? 0;
      if (url == null ||
          url.isEmpty ||
          initRange == null ||
          indexRange == null ||
          clen <= 0) {
        continue;
      }

      final initStart = int.tryParse(initRange['start']?.toString() ?? '') ?? -1;
      final initEnd = int.tryParse(initRange['end']?.toString() ?? '') ?? -1;
      final idxStart = int.tryParse(indexRange['start']?.toString() ?? '') ?? -1;
      final idxEnd = int.tryParse(indexRange['end']?.toString() ?? '') ?? -1;
      if (initStart < 0 || initEnd < initStart || idxStart < 0 || idxEnd < idxStart) {
        continue;
      }

      final approxMs = int.tryParse(raw['approxDurationMs']?.toString() ?? '') ?? 0;
      if (approxMs > exactApproxMs) exactApproxMs = approxMs;

      final mimeType = mimeRaw.split(';').first.trim().toLowerCase();
      final codecsMatch = RegExp(r'codecs="([^"]+)"').firstMatch(mimeRaw);
      final codecs = codecsMatch?.group(1) ?? '';
      final itag = (raw['itag'] as num?)?.toInt() ?? 0;
      final bitrate = (raw['bitrate'] as num?)?.toInt() ?? 0;

      // Keep hardware-friendly MP4 H.264 video & MP4 AAC audio for universal Android TV support
      if (mimeType == 'video/mp4' && codecs.toLowerCase().startsWith('avc1')) {
        final w = (raw['width'] as num?)?.toInt() ?? 0;
        final h = (raw['height'] as num?)?.toInt() ?? 0;
        final fps = (raw['fps'] as num?)?.toInt() ?? 30;
        if (w > 0 && h > 0) {
          videoCandidates.add(DashTrackSpec(
            itag: itag,
            url: url,
            mimeType: mimeType,
            codecs: codecs,
            bitrate: bitrate,
            contentLength: clen,
            initStart: initStart,
            initEnd: initEnd,
            indexStart: idxStart,
            indexEnd: idxEnd,
            width: w,
            height: h,
            fps: fps,
            userAgent: _iosProducerUa,
          ));
        }
      } else if (mimeType == 'audio/mp4' && codecs.toLowerCase().startsWith('mp4a')) {
        final sr = int.tryParse(raw['audioSampleRate']?.toString() ?? '') ?? 44100;
        audioCandidates.add(DashTrackSpec(
          itag: itag,
          url: url,
          mimeType: mimeType,
          codecs: codecs,
          bitrate: bitrate,
          contentLength: clen,
          initStart: initStart,
          initEnd: initEnd,
          indexStart: idxStart,
          indexEnd: idxEnd,
          audioSampleRate: sr,
          userAgent: _iosProducerUa,
        ));
      }
    }

    DashTrackSpec? chosenVideo = _pickBestVideoTrack(videoCandidates, maxResolution);
    DashTrackSpec? chosenAudio = _pickBestAudioTrack(audioCandidates);

    // Probe chosen video stream (also warms TLS keep-alive socket for instant playback)
    if (chosenVideo != null && chosenAudio != null) {
      final ok = await _probeStreamRange(chosenVideo.url, _iosProducerUa);
      if (!ok) {
        chosenVideo = null;
        chosenAudio = null;
      }
    } else {
      chosenVideo = null;
      chosenAudio = null;
    }

    String? muxedUrl;
    int? muxedClen;
    if (muxedList.isNotEmpty) {
      for (final m in muxedList) {
        if (m is Map<String, dynamic> && m['url'] != null) {
          muxedUrl = m['url'].toString();
          muxedClen = int.tryParse(m['contentLength']?.toString() ?? '');
        }
      }
    }

    if (chosenVideo == null && (hlsUrl == null || hlsUrl.isEmpty) && muxedUrl == null) {
      return null;
    }

    final sampleUrl = chosenVideo?.url ?? hlsUrl ?? muxedUrl!;
    final expiresAt = _parseExpiry(sampleUrl);
    final effectiveHeight = chosenVideo != null
        ? _effectiveTierHeight(chosenVideo.width ?? 0, chosenVideo.height ?? 0)
        : maxResolution;

    final int durationMs = exactApproxMs > 0
        ? exactApproxMs
        : (lengthSec > 0 ? lengthSec * 1000 : 300000);

    return ResolvedYoutubeStream(
      videoId: videoId,
      qualityLabel: _formatQualityBadge(effectiveHeight),
      height: effectiveHeight,
      durationMs: durationMs,
      dashVideo: chosenVideo,
      dashAudio: chosenAudio,
      hlsMasterUrl: hlsUrl,
      muxedUrl: muxedUrl,
      muxedContentLength: muxedClen,
      userAgent: _iosProducerUa,
      expiresAt: expiresAt,
    );
  }

  Future<ResolvedYoutubeStream?> _extractViaFallbackExplode(
    String videoId,
    int maxResolution,
  ) async {
    if (_fallbackYt == null) {
      if (!kIsWeb && Platform.isAndroid && _platformChannel != null) {
        _webViewSolver = AndroidWebViewEJSSolver(_platformChannel);
      }
      _fallbackYt = yt.YoutubeExplode(jsSolver: _webViewSolver);
    }

    final manifest = await _fallbackYt!.videos.streamsClient.getManifest(
      videoId,
      ytClients: [
        yt.YoutubeApiClient.tv,
        yt.YoutubeApiClient.safari,
        yt.YoutubeApiClient.mweb,
        yt.YoutubeApiClient.androidSdkless,
      ],
    );

    const fallbackUa =
        'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko)';

    // Try building DASH from MP4 videoOnly + audioOnly by inspecting ISO-BMFF header boxes
    final mp4Videos = manifest.videoOnly
        .where((s) =>
            s.container.name.toLowerCase() == 'mp4' &&
            s.videoCodec.toLowerCase().startsWith('avc1'))
        .toList();
    final mp4Audios = manifest.audioOnly
        .where((s) =>
            s.container.name.toLowerCase() == 'mp4' &&
            s.audioCodec.toLowerCase().startsWith('mp4a'))
        .toList();

    if (mp4Videos.isNotEmpty && mp4Audios.isNotEmpty) {
      final maxW = _maxWidthForTier(maxResolution);
      var fitting = mp4Videos
          .where((v) =>
              v.videoResolution.height <= maxResolution &&
              v.videoResolution.width <= maxW)
          .toList();
      if (fitting.isEmpty) fitting = List.of(mp4Videos);
      fitting.sort((a, b) {
        final areaA = a.videoResolution.width * a.videoResolution.height;
        final areaB = b.videoResolution.width * b.videoResolution.height;
        if (areaA != areaB) return areaB.compareTo(areaA);
        return b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond);
      });

      mp4Audios.sort(
          (a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond));

      final bestV = fitting.first;
      final bestA = mp4Audios.first;

      final vBoxes = await _inspectMp4DashRanges(bestV.url.toString(), fallbackUa);
      final aBoxes = await _inspectMp4DashRanges(bestA.url.toString(), fallbackUa);

      if (vBoxes != null && aBoxes != null) {
        final vTrack = DashTrackSpec(
          itag: bestV.tag,
          url: bestV.url.toString(),
          mimeType: 'video/mp4',
          codecs: bestV.videoCodec,
          bitrate: bestV.bitrate.bitsPerSecond,
          contentLength: bestV.size.totalBytes,
          initStart: vBoxes.$1,
          initEnd: vBoxes.$2,
          indexStart: vBoxes.$3,
          indexEnd: vBoxes.$4,
          width: bestV.videoResolution.width,
          height: bestV.videoResolution.height,
          fps: bestV.framerate.framesPerSecond.round(),
          userAgent: fallbackUa,
        );
        final aTrack = DashTrackSpec(
          itag: bestA.tag,
          url: bestA.url.toString(),
          mimeType: 'audio/mp4',
          codecs: bestA.audioCodec,
          bitrate: bestA.bitrate.bitsPerSecond,
          contentLength: bestA.size.totalBytes,
          initStart: aBoxes.$1,
          initEnd: aBoxes.$2,
          indexStart: aBoxes.$3,
          indexEnd: aBoxes.$4,
          audioSampleRate: 44100,
          userAgent: fallbackUa,
        );
        final tierH = _effectiveTierHeight(
            bestV.videoResolution.width, bestV.videoResolution.height);
        return ResolvedYoutubeStream(
          videoId: videoId,
          qualityLabel: _formatQualityBadge(tierH),
          height: tierH,
          durationMs: vBoxes.$5 > 0 ? vBoxes.$5 : 300000,
          dashVideo: vTrack,
          dashAudio: aTrack,
          userAgent: fallbackUa,
          expiresAt: _parseExpiry(bestV.url.toString()),
        );
      }
    }

    // Fallback to muxed if available
    if (manifest.muxed.isNotEmpty) {
      final muxed = manifest.muxed.toList()
        ..sort((a, b) =>
            b.videoResolution.height.compareTo(a.videoResolution.height));
      final best = muxed.first;
      return ResolvedYoutubeStream(
        videoId: videoId,
        qualityLabel: _formatQualityBadge(best.videoResolution.height),
        height: best.videoResolution.height,
        durationMs: 300000,
        muxedUrl: best.url.toString(),
        muxedContentLength: best.size.totalBytes,
        userAgent: fallbackUa,
        expiresAt: _parseExpiry(best.url.toString()),
      );
    }

    return null;
  }

  static int _maxWidthForTier(int maxResolution) {
    if (maxResolution >= 2160) return 3840;
    if (maxResolution >= 1080) return 1920;
    if (maxResolution >= 720) return 1280;
    return 854;
  }

  static int _effectiveTierHeight(int width, int height) {
    if (width >= 3800 || height >= 2000) return 2160;
    if (width >= 2500 || height >= 1400) return 1440;
    if (width >= 1900 || height >= 1000) return 1080;
    if (width >= 1200 || height >= 700) return 720;
    if (width >= 800 || height >= 460) return 480;
    return height > 0 ? height : 360;
  }

  static String _formatQualityBadge(int height) {
    if (height >= 2160) return '4K Ultra HD';
    if (height >= 1080) return 'Full HD 1080p';
    if (height >= 720) return 'HD 720p';
    return '${height}p';
  }

  static DashTrackSpec? _pickBestVideoTrack(
    List<DashTrackSpec> tracks,
    int maxResolution,
  ) {
    if (tracks.isEmpty) return null;
    final maxW = _maxWidthForTier(maxResolution);
    var fitting = tracks
        .where((t) => (t.height ?? 0) <= maxResolution && (t.width ?? 0) <= maxW)
        .toList();
    if (fitting.isEmpty) {
      fitting = List.of(tracks)
        ..sort((a, b) => (a.height ?? 0).compareTo(b.height ?? 0));
      return fitting.first;
    }
    fitting.sort((a, b) {
      final areaA = (a.width ?? 0) * (a.height ?? 0);
      final areaB = (b.width ?? 0) * (b.height ?? 0);
      if (areaA != areaB) return areaB.compareTo(areaA);
      final fpsCmp = (b.fps ?? 30).compareTo(a.fps ?? 30);
      if (fpsCmp != 0) return fpsCmp;
      return b.bitrate.compareTo(a.bitrate);
    });
    return fitting.first;
  }

  static DashTrackSpec? _pickBestAudioTrack(List<DashTrackSpec> tracks) {
    if (tracks.isEmpty) return null;
    final sorted = List.of(tracks)
      ..sort((a, b) {
        // Prefer standard AAC-LC (mp4a.40.2 ~128kbps) over HE-AAC (mp4a.40.5 ~48kbps)
        final aLc = a.codecs.contains('40.2') ? 1 : 0;
        final bLc = b.codecs.contains('40.2') ? 1 : 0;
        if (aLc != bLc) return bLc.compareTo(aLc);
        return b.bitrate.compareTo(a.bitrate);
      });
    return sorted.first;
  }

  static DateTime _parseExpiry(String url) {
    final match = RegExp(r'[?&/]expire[=/](\d{9,12})').firstMatch(url);
    if (match != null) {
      final epochSec = int.tryParse(match.group(1)!);
      if (epochSec != null) {
        final exp = DateTime.fromMillisecondsSinceEpoch(epochSec * 1000)
            .subtract(const Duration(minutes: 15));
        final maxCap = DateTime.now().add(const Duration(hours: 2));
        return exp.isBefore(maxCap) ? exp : maxCap;
      }
    }
    return DateTime.now().add(const Duration(hours: 1));
  }

  Future<bool> _probeStreamRange(String url, String ua) async {
    try {
      final req = await _mediaHttpClient
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 6));
      req.headers.set('User-Agent', ua);
      req.headers.set('Range', 'bytes=0-740');
      final resp = await req.close().timeout(const Duration(seconds: 6));
      await resp.drain<void>();
      return resp.statusCode == 206 || resp.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Parses ftyp + moov (initRange) and sidx (indexRange) + durationMs from the first 4 KB of an MP4/M4A.
  Future<(int, int, int, int, int)?> _inspectMp4DashRanges(
    String url,
    String ua,
  ) async {
    try {
      final req = await _mediaHttpClient
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 6));
      req.headers.set('User-Agent', ua);
      req.headers.set('Range', 'bytes=0-4095');
      final resp = await req.close().timeout(const Duration(seconds: 6));
      if (resp.statusCode != 206 && resp.statusCode != 200) {
        await resp.drain<void>();
        return null;
      }
      final bytes = await consolidateHttpClientResponseBytes(resp);
      final data = ByteData.sublistView(bytes);

      int offset = 0;
      int? initEnd;
      int? sidxStart;
      int? sidxEnd;
      int durationMs = 0;

      while (offset + 8 <= bytes.length) {
        final boxSize = data.getUint32(offset);
        if (boxSize < 8) break;
        final boxType = ascii.decode(bytes.sublist(offset + 4, offset + 8),
            allowInvalid: true);

        if (boxType == 'moov') {
          initEnd = offset + boxSize - 1;
          durationMs = _parseMvhdDurationMs(bytes, offset + 8,
              math.min(offset + boxSize, bytes.length));
        } else if (boxType == 'sidx') {
          sidxStart = offset;
          sidxEnd = offset + boxSize - 1;
          break;
        }
        offset += boxSize;
      }

      if (initEnd != null && sidxStart != null && sidxEnd != null) {
        return (0, initEnd, sidxStart, sidxEnd, durationMs);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static int _parseMvhdDurationMs(Uint8List bytes, int start, int end) {
    final data = ByteData.sublistView(bytes);
    int pos = start;
    while (pos + 8 <= end) {
      final sz = data.getUint32(pos);
      if (sz < 8) break;
      final type =
          ascii.decode(bytes.sublist(pos + 4, pos + 8), allowInvalid: true);
      if (type == 'mvhd' && pos + 28 <= end) {
        final version = bytes[pos + 8];
        if (version == 0 && pos + 28 <= end) {
          final timescale = data.getUint32(pos + 20);
          final dur = data.getUint32(pos + 24);
          if (timescale > 0) return ((dur * 1000) / timescale).round();
        } else if (version == 1 && pos + 36 <= end) {
          final timescale = data.getUint32(pos + 28);
          final dur = data.getUint64(pos + 32);
          if (timescale > 0) return ((dur * 1000) / timescale).round();
        }
        break;
      }
      pos += sz;
    }
    return 0;
  }

  /// Registers a playback session on the local proxy and returns the URL + formatHint for ExoPlayer.
  Future<PreparedPlaybackSource?> preparePlaybackSource(
    ResolvedYoutubeStream stream, {
    required int maxResolution,
    bool preferHls = false,
  }) async {
    await startProxy();
    final sessionId = 's${++_sessionCounter}_${DateTime.now().millisecondsSinceEpoch}';
    _sessions[sessionId] = _ProxySession(
      stream: stream,
      maxResolution: maxResolution,
    );
    while (_sessions.length > 8) {
      _sessions.remove(_sessions.keys.first);
    }

    if (!preferHls && stream.hasDash) {
      return PreparedPlaybackSource(
        uri: Uri.parse('http://127.0.0.1:$_proxyPort/dash/$sessionId.mpd'),
        formatHint: VideoFormat.dash,
        mode: 'dash',
        qualityLabel: stream.qualityLabel,
      );
    }

    if (stream.hasHls) {
      return PreparedPlaybackSource(
        uri: Uri.parse('http://127.0.0.1:$_proxyPort/hls/$sessionId/master.m3u8'),
        formatHint: VideoFormat.hls,
        mode: 'hls',
        qualityLabel: stream.qualityLabel,
      );
    }

    if (stream.hasDash) {
      return PreparedPlaybackSource(
        uri: Uri.parse('http://127.0.0.1:$_proxyPort/dash/$sessionId.mpd'),
        formatHint: VideoFormat.dash,
        mode: 'dash',
        qualityLabel: stream.qualityLabel,
      );
    }

    if (stream.hasMuxed) {
      return PreparedPlaybackSource(
        uri: Uri.parse('http://127.0.0.1:$_proxyPort/media/$sessionId/muxed.mp4'),
        formatHint: null,
        mode: 'muxed',
        qualityLabel: stream.qualityLabel,
      );
    }

    return null;
  }

  /// Wraps a raw fallback directUrl through the SSL-safe local proxy.
  Future<PreparedPlaybackSource> prepareDirectFallbackUrl(String directUrl) async {
    await startProxy();
    final sessionId = 'd${++_sessionCounter}_${DateTime.now().millisecondsSinceEpoch}';
    _sessions[sessionId] = _ProxySession(
      stream: ResolvedYoutubeStream(
        videoId: 'direct',
        qualityLabel: 'Tiêu chuẩn',
        height: 360,
        durationMs: 300000,
        muxedUrl: directUrl,
        userAgent: _iosProducerUa,
        expiresAt: DateTime.now().add(const Duration(minutes: 30)),
      ),
      maxResolution: 1080,
    );
    while (_sessions.length > 8) {
      _sessions.remove(_sessions.keys.first);
    }
    return PreparedPlaybackSource(
      uri: Uri.parse('http://127.0.0.1:$_proxyPort/media/$sessionId/muxed.mp4'),
      formatHint: null,
      mode: 'direct',
      qualityLabel: 'Tiêu chuẩn',
    );
  }

  Future<void> _handleProxyRequest(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    try {
      if (segments.length == 2 &&
          segments[0] == 'dash' &&
          segments[1].endsWith('.mpd')) {
        final sessionId =
            segments[1].substring(0, segments[1].length - '.mpd'.length);
        await _serveDashManifest(request, sessionId);
        return;
      }

      if (segments.length == 3 && segments[0] == 'media') {
        final sessionId = segments[1];
        final trackName = segments[2];
        await _serveMediaTrack(request, sessionId, trackName);
        return;
      }

      if (segments.length == 3 && segments[0] == 'hls') {
        final sessionId = segments[1];
        final action = segments[2];
        if (action == 'master.m3u8') {
          await _serveFilteredHlsMaster(request, sessionId);
          return;
        } else if (action == 'proxy') {
          await _serveHlsProxyTarget(request, sessionId);
          return;
        }
      }

      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    } catch (e) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _serveDashManifest(HttpRequest request, String sessionId) async {
    final session = _sessions[sessionId];
    if (session == null || !session.stream.hasDash) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final v = session.stream.dashVideo!;
    final a = session.stream.dashAudio!;
    final durSec = (session.stream.durationMs / 1000.0).toStringAsFixed(3);
    final baseUrl = 'http://127.0.0.1:$_proxyPort/media/$sessionId';

    final mpd = '''<?xml version="1.0" encoding="UTF-8"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011"
     profiles="urn:mpeg:dash:profile:isoff-on-demand:2011"
     type="static"
     minBufferTime="PT1.5S"
     mediaPresentationDuration="PT${durSec}S">
  <Period duration="PT${durSec}S">
    <AdaptationSet id="0" contentType="video" mimeType="${v.mimeType}" subsegmentAlignment="true">
      <Representation id="${v.itag}" codecs="${v.codecs}" width="${v.width ?? 1920}" height="${v.height ?? 1080}" frameRate="${v.fps ?? 30}" bandwidth="${v.bitrate}">
        <BaseURL>$baseUrl/video</BaseURL>
        <SegmentBase indexRange="${v.indexStart}-${v.indexEnd}">
          <Initialization range="${v.initStart}-${v.initEnd}"/>
        </SegmentBase>
      </Representation>
    </AdaptationSet>
    <AdaptationSet id="1" contentType="audio" mimeType="${a.mimeType}" subsegmentAlignment="true">
      <Representation id="${a.itag}" codecs="${a.codecs}" audioSamplingRate="${a.audioSampleRate ?? 44100}" bandwidth="${a.bitrate}">
        <AudioChannelConfiguration schemeIdUri="urn:mpeg:dash:23003:3:audio_channel_configuration:2011" value="2"/>
        <BaseURL>$baseUrl/audio</BaseURL>
        <SegmentBase indexRange="${a.indexStart}-${a.indexEnd}">
          <Initialization range="${a.initStart}-${a.initEnd}"/>
        </SegmentBase>
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>''';

    final bytes = utf8.encode(mpd);
    request.response.statusCode = HttpStatus.ok;
    request.response.headers.set('Content-Type', 'application/dash+xml; charset=utf-8');
    request.response.headers.contentLength = bytes.length;
    if (request.method != 'HEAD') {
      request.response.add(bytes);
    }
    await request.response.close();
  }

  Future<void> _serveMediaTrack(
    HttpRequest request,
    String sessionId,
    String trackName,
  ) async {
    final session = _sessions[sessionId];
    if (session == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    String? targetUrl;
    String contentType = 'video/mp4';
    int? knownTotalLength;
    String ua = session.stream.userAgent;

    if (trackName == 'video' && session.stream.dashVideo != null) {
      final v = session.stream.dashVideo!;
      targetUrl = v.url;
      contentType = v.mimeType;
      knownTotalLength = v.contentLength;
      ua = v.userAgent;
    } else if (trackName == 'audio' && session.stream.dashAudio != null) {
      final a = session.stream.dashAudio!;
      targetUrl = a.url;
      contentType = a.mimeType;
      knownTotalLength = a.contentLength;
      ua = a.userAgent;
    } else if (trackName.startsWith('muxed') && session.stream.muxedUrl != null) {
      targetUrl = session.stream.muxedUrl;
      contentType = 'video/mp4';
      knownTotalLength = session.stream.muxedContentLength;
    }

    if (targetUrl == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    // If total length is unknown (e.g. direct fallback), forward directly
    if (knownTotalLength == null || knownTotalLength <= 0) {
      await _forwardSingleStream(request, targetUrl, ua);
      return;
    }

    final total = knownTotalLength;
    if (request.method == 'HEAD') {
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.set('Content-Type', contentType);
      request.response.headers.set('Accept-Ranges', 'bytes');
      request.response.headers.contentLength = total;
      await request.response.close();
      return;
    }

    int start = 0;
    int end = total - 1;
    bool isPartial = false;

    final rangeHeader = request.headers.value('range');
    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      isPartial = true;
      final parts = rangeHeader.substring(6).split('-');
      if (parts.isNotEmpty && parts[0].isNotEmpty) {
        start = int.tryParse(parts[0]) ?? 0;
      }
      if (parts.length > 1 && parts[1].isNotEmpty) {
        end = int.tryParse(parts[1]) ?? (total - 1);
      }
    }

    if (start < 0 || start >= total || end < start) {
      request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      request.response.headers.set('Content-Range', 'bytes */$total');
      await request.response.close();
      return;
    }
    if (end >= total) end = total - 1;

    request.response.bufferOutput = false;
    request.response.statusCode =
        isPartial ? HttpStatus.partialContent : HttpStatus.ok;
    request.response.headers.set('Content-Type', contentType);
    request.response.headers.set('Accept-Ranges', 'bytes');
    if (isPartial) {
      request.response.headers.set('Content-Range', 'bytes $start-$end/$total');
    }
    request.response.headers.contentLength = end - start + 1;

    int cursor = start;
    final targetUri = Uri.parse(targetUrl);

    try {
      while (cursor <= end) {
        final chunkEnd = math.min(cursor + _dashChunkSize - 1, end);
        bool chunkDone = false;

        for (int attempt = 0; attempt < 2 && !chunkDone; attempt++) {
          HttpClientResponse? upstreamResp;
          int bytesWrittenThisAttempt = 0;
          try {
            final req = await _mediaHttpClient
                .getUrl(targetUri)
                .timeout(const Duration(seconds: 8));
            req.headers.set('User-Agent', ua);
            req.headers.set('Range', 'bytes=$cursor-$chunkEnd');
            upstreamResp =
                await req.close().timeout(const Duration(seconds: 8));

            if (upstreamResp.statusCode != 206 && upstreamResp.statusCode != 200) {
              await upstreamResp.drain<void>();
              if (attempt == 1) {
                await request.response.close();
                return;
              }
              continue;
            }

            await for (final data in upstreamResp) {
              request.response.add(data);
              bytesWrittenThisAttempt += data.length;
              cursor += data.length;
            }
            chunkDone = true;
          } on SocketException {
            // If downstream client (ExoPlayer seek/dispose) disconnected, exit cleanly
            if (bytesWrittenThisAttempt > 0 && attempt == 1) {
              return;
            }
          } on HttpException {
            return;
          }
        }

        if (!chunkDone) break;
      }
      await request.response.close();
    } catch (_) {
      // Downstream ExoPlayer closed socket (e.g. seek or next song)
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _forwardSingleStream(
    HttpRequest request,
    String targetUrl,
    String ua,
  ) async {
    final req = await _mediaHttpClient.openUrl(request.method, Uri.parse(targetUrl));
    req.headers.set('User-Agent', ua);
    final range = request.headers.value('range');
    if (range != null) req.headers.set('Range', range);

    final resp = await req.close();
    request.response.statusCode = resp.statusCode;
    resp.headers.forEach((name, values) {
      if (const [
        'content-type',
        'content-length',
        'content-range',
        'accept-ranges',
      ].contains(name.toLowerCase())) {
        for (final v in values) {
          request.response.headers.add(name, v);
        }
      }
    });
    if (request.method != 'HEAD') {
      await resp.pipe(request.response);
    } else {
      await resp.drain<void>();
      await request.response.close();
    }
  }

  Future<String> _decodeHttpTextResponse(HttpClientResponse resp) async {
    final encoding =
        resp.headers.value(HttpHeaders.contentEncodingHeader)?.toLowerCase() ?? '';
    if (encoding.contains('gzip')) {
      return await resp.transform(gzip.decoder).transform(utf8.decoder).join();
    }
    return await resp.transform(utf8.decoder).join();
  }

  Future<void> _serveFilteredHlsMaster(
    HttpRequest request,
    String sessionId,
  ) async {
    final session = _sessions[sessionId];
    if (session == null || !session.stream.hasHls) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final masterUri = Uri.parse(session.stream.hlsMasterUrl!);
    final req = await _mediaHttpClient.getUrl(masterUri);
    req.headers.set('User-Agent', session.stream.userAgent);
    final resp = await req.close();
    if (resp.statusCode != 200) {
      await resp.drain<void>();
      request.response.statusCode = resp.statusCode;
      await request.response.close();
      return;
    }

    final masterText = await _decodeHttpTextResponse(resp);
    final filtered = _filterAndRewriteMasterM3u8(
      masterText,
      masterUri,
      sessionId,
      session.maxResolution,
    );

    final bytes = utf8.encode(filtered);
    request.response.statusCode = HttpStatus.ok;
    request.response.headers
        .set('Content-Type', 'application/vnd.apple.mpegurl; charset=utf-8');
    request.response.headers.contentLength = bytes.length;
    if (request.method != 'HEAD') {
      request.response.add(bytes);
    }
    await request.response.close();
  }

  /// Locks HLS to the single sharpest variant <= [maxResolution] so ExoPlayer starts at 1080p immediately,
  /// and routes all sub-playlists through our SSL-tolerant local proxy.
  String _filterAndRewriteMasterM3u8(
    String rawM3u8,
    Uri baseUri,
    String sessionId,
    int maxResolution,
  ) {
    final lines = rawM3u8
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    final headerLines = <String>['#EXTM3U'];
    final mediaAudioByGroup = <String, List<String>>{};
    final variants = <({int width, int height, int bandwidth, String? audioGroup, String infLine, String uriLine})>[];

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line == '#EXTM3U') continue;
      if (line.startsWith('#EXT-X-INDEPENDENT-SEGMENTS')) {
        headerLines.add(line);
      } else if (line.startsWith('#EXT-X-MEDIA:')) {
        final groupMatch = RegExp(r'GROUP-ID="([^"]+)"').firstMatch(line);
        final rewritten = line.replaceAllMapped(
          RegExp(r'URI="([^"]+)"'),
          (m) => 'URI="${_wrapHlsProxyUrl(baseUri.resolve(m.group(1)!), sessionId)}"',
        );
        final gid = groupMatch?.group(1) ?? '_default';
        (mediaAudioByGroup[gid] ??= []).add(rewritten);
      } else if (line.startsWith('#EXT-X-STREAM-INF:') && i + 1 < lines.length) {
        final uriLine = lines[++i];
        int w = 0;
        int h = 0;
        final resMatch = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(line);
        if (resMatch != null) {
          w = int.tryParse(resMatch.group(1)!) ?? 0;
          h = int.tryParse(resMatch.group(2)!) ?? 0;
        }
        final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
        final bw = int.tryParse(bwMatch?.group(1) ?? '') ?? 0;
        final audioMatch = RegExp(r'AUDIO="([^"]+)"').firstMatch(line);
        variants.add((
          width: w,
          height: h,
          bandwidth: bw,
          audioGroup: audioMatch?.group(1),
          infLine: line,
          uriLine: _wrapHlsProxyUrl(baseUri.resolve(uriLine), sessionId),
        ));
      }
    }

    if (variants.isEmpty) return rawM3u8;

    final maxW = _maxWidthForTier(maxResolution);
    var fitting = variants
        .where((v) => v.height <= maxResolution && v.width <= maxW)
        .toList();
    if (fitting.isEmpty) {
      fitting = List.of(variants)..sort((a, b) => a.height.compareTo(b.height));
    } else {
      fitting.sort((a, b) {
        final areaA = a.width * a.height;
        final areaB = b.width * b.height;
        if (areaA != areaB) return areaB.compareTo(areaA);
        return b.bandwidth.compareTo(a.bandwidth);
      });
    }

    final best = fitting.first;
    final out = <String>[...headerLines];
    if (best.audioGroup != null && mediaAudioByGroup.containsKey(best.audioGroup)) {
      out.addAll(mediaAudioByGroup[best.audioGroup]!);
    } else {
      for (final groupLines in mediaAudioByGroup.values) {
        out.addAll(groupLines);
      }
    }
    out.add(best.infLine);
    out.add(best.uriLine);
    return '${out.join('\n')}\n';
  }

  String _wrapHlsProxyUrl(Uri target, String sessionId) {
    final encoded = base64Url.encode(utf8.encode(target.toString()));
    return 'http://127.0.0.1:$_proxyPort/hls/$sessionId/proxy?u=$encoded';
  }

  Future<void> _serveHlsProxyTarget(
    HttpRequest request,
    String sessionId,
  ) async {
    final session = _sessions[sessionId];
    final encoded = request.uri.queryParameters['u'];
    if (session == null || encoded == null || encoded.isEmpty) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final targetUrl = utf8.decode(base64Url.decode(encoded));
    final targetUri = Uri.parse(targetUrl);

    final req = await _mediaHttpClient.getUrl(targetUri);
    req.headers.set('User-Agent', session.stream.userAgent);
    final range = request.headers.value('range');
    if (range != null) req.headers.set('Range', range);

    final resp = await req.close();
    final ct = resp.headers.contentType?.mimeType.toLowerCase() ?? '';
    final isPlaylist = ct.contains('mpegurl') ||
        targetUri.path.endsWith('.m3u8') ||
        targetUri.path.contains('/hls_playlist/');

    if (resp.statusCode == 200 && isPlaylist && !targetUri.path.endsWith('.ts')) {
      final text = await _decodeHttpTextResponse(resp);
      final rewritten = text.split('\n').map((rawLine) {
        final trimmed = rawLine.trim();
        if (trimmed.isEmpty) return '';
        if (trimmed.startsWith('#')) {
          return trimmed.replaceAllMapped(
            RegExp(r'URI="([^"]+)"'),
            (m) => 'URI="${_wrapHlsProxyUrl(targetUri.resolve(m.group(1)!), sessionId)}"',
          );
        }
        return _wrapHlsProxyUrl(targetUri.resolve(trimmed), sessionId);
      }).join('\n');

      final bytes = utf8.encode(rewritten);
      request.response.statusCode = HttpStatus.ok;
      request.response.headers
          .set('Content-Type', 'application/vnd.apple.mpegurl; charset=utf-8');
      request.response.headers.contentLength = bytes.length;
      if (request.method != 'HEAD') {
        request.response.add(bytes);
      }
      await request.response.close();
      return;
    }

    request.response.bufferOutput = false;
    request.response.statusCode = resp.statusCode;
    resp.headers.forEach((name, values) {
      if (const [
        'content-type',
        'content-length',
        'content-range',
        'accept-ranges',
      ].contains(name.toLowerCase())) {
        for (final v in values) {
          request.response.headers.add(name, v);
        }
      }
    });
    if (request.method != 'HEAD') {
      await resp.pipe(request.response);
    } else {
      await resp.drain<void>();
      await request.response.close();
    }
  }

  void dispose() {
    _sessions.clear();
    _streamCache.clear();
    _proxyServer?.close(force: true);
    _proxyServer = null;
    _mediaHttpClient.close(force: true);
    _ytHttpClient.close();
    _fallbackYt?.close();
    _webViewSolver?.dispose();
  }
}
