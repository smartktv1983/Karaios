import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:crypto/crypto.dart';
import 'package:marquee/marquee.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'services/youtube_service.dart';

class _RemoteHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..badCertificateCallback =
          (X509Certificate cert, String host, int port) => true;
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = _RemoteHttpOverrides();
  runApp(const RemoteApp());
}

const String kRemoteFlavor =
    String.fromEnvironment('REMOTE_FLAVOR', defaultValue: 'tv_only');
const bool kIsAllInOneFlavor = kRemoteFlavor == 'all';
const bool kIsTvOnlyFlavor = kRemoteFlavor == 'tv_only';
const bool kIsDirectOnlyFlavor = kRemoteFlavor == 'direct_only';

class RemoteApp extends StatelessWidget {
  const RemoteApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF1A0033),
        primaryColor: Colors.purple,
      ),
      home: const MainRemoteScreen(),
    );
  }
}

class MainRemoteScreen extends StatefulWidget {
  const MainRemoteScreen({super.key});
  @override
  State<MainRemoteScreen> createState() => _MainRemoteScreenState();
}

class _MainRemoteScreenState extends State<MainRemoteScreen>
    with WidgetsBindingObserver {
  // KHAI BÁO KÊNH GIAO TIẾP VỚI LÕI ANDROID
  static const platform = MethodChannel('com.anhbaotv.remote/speech');

  // --- KẾT NỐI TIVI (HỖ TRỢ NHIỀU TIVI CÙNG LÚC) ---
  WebSocket? _ws;
  final Map<String, WebSocket> _extraTvSockets = {};
  bool _isConnected = false;
  bool _isConnecting = false;
  String _currentIp = "";

  int get _connectedTvCount {
    int count = (_ws != null && _ws!.readyState == WebSocket.open) ? 1 : 0;
    for (final s in _extraTvSockets.values) {
      if (s.readyState == WebSocket.open) count++;
    }
    return count;
  }
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;

  Map<String, dynamic>? _currentSong; // Bài đang phát trên Tivi
  List<dynamic> _queue = []; // Hàng đợi trên Tivi
  bool _tvIsPaused = false;
  bool _tvVocalOff = false;
  bool _showModeSelector = kIsAllInOneFlavor;
  bool _isDirectSingingMode = kIsDirectOnlyFlavor;
  bool _showDirectSettingsOverlay = false;
  int _currentIndex = 0; // 0: Bài hát, 1: Danh sách, 2: Kênh, 3: Cài đặt TV

  // --- ĐỒNG BỘ CÀI ĐẶT APP BAOKARA TRÊN TV ---
  static const String _defaultTvGreeting =
      "CHÀO MỪNG QUÝ KHÁCH ĐẾN VỚI KARAOKE BAOKARA - CHÚC QUÝ KHÁCH CA HÁT VUI VẺ!";
  String _tvGreetingText = _defaultTvGreeting;
  double _tvGreetingSpeed = 48.0;
  double _tvGreetingSize = 20.0;
  int _tvGreetingColor = 1;
  double _tvSongSpeed = 48.0;
  double _tvSongSize = 20.0;
  int _tvSongColor = 0;
  int _tvMaxResolution = 0;
  bool _tvAutoStartOnBoot = false;
  bool _tvScoringEnabled = false;
  bool _tvShowRecommendations = true;
  bool _tvShowSearchControls = true;
  String _remoteSettingsPassword = "0000";
  bool _isRemoteSettingsUnlocked = true;
  bool _isRemoteSettingsLockedByAdmin = false;
  int _remoteThemeIndex = 0;

  static const List<Map<String, dynamic>> _remoteThemes = [
    {
      'name': 'Tím Hoàng Gia',
      'swatch': Color(0xFF8E24AA),
      'phoneBg': [Color(0xFF1A0033), Color(0xFF0E001F)],
      'tabletBg': [Color(0xFF0D1B5E), Color(0xFF151952), Color(0xFF090D2E)],
    },
    {
      'name': 'Xanh Đại Dương',
      'swatch': Color(0xFF0288D1),
      'phoneBg': [Color(0xFF091E42), Color(0xFF050F24)],
      'tabletBg': [Color(0xFF0A2A66), Color(0xFF0D1F4D), Color(0xFF06102B)],
    },
    {
      'name': 'Đỏ Ruby',
      'swatch': Color(0xFFD81B60),
      'phoneBg': [Color(0xFF3B081B), Color(0xFF18030D)],
      'tabletBg': [Color(0xFF4A0A22), Color(0xFF2B0718), Color(0xFF14030C)],
    },
    {
      'name': 'Xanh Ngọc',
      'swatch': Color(0xFF00897B),
      'phoneBg': [Color(0xFF062C2B), Color(0xFF031717)],
      'tabletBg': [Color(0xFF073B3A), Color(0xFF052426), Color(0xFF021214)],
    },
    {
      'name': 'Vàng Gold',
      'swatch': Color(0xFFFFB300),
      'phoneBg': [Color(0xFF2A1D06), Color(0xFF140D02)],
      'tabletBg': [Color(0xFF362508), Color(0xFF211605), Color(0xFF100A02)],
    },
    {
      'name': 'Đen Tối Giản',
      'swatch': Color(0xFF424242),
      'phoneBg': [Color(0xFF121218), Color(0xFF08080B)],
      'tabletBg': [Color(0xFF161822), Color(0xFF0E1017), Color(0xFF07080C)],
    },
  ];
  String _tvWallpaperMode = 'preset';
  int _tvWallpaperPresetIndex = 0;
  String _tvWallpaperCustomValue = '';
  int _editingTvMarqueeTab = 0; // 0: Tiêu đề bài hát, 1: Lời chào

  static const List<Color> _tvMarqueePalette = [
    Colors.white,
    Colors.amberAccent,
    Colors.cyanAccent,
    Colors.lightGreenAccent,
    Color(0xFFFF4D94),
    Colors.deepOrangeAccent,
  ];
  static const List<String> _tvMarqueeColorNames = [
    "Trắng",
    "Vàng",
    "Xanh Ngọc",
    "Xanh Lá",
    "Hồng",
    "Cam",
  ];
  static const List<String> _tvWallpaperPresetNames = [
    "Sân Khấu KTV",
    "Micro Nốt Nhạc",
    "Micro Sân Khấu Tím",
    "Vòng Tròn Âm Nhạc",
    "Sóng Âm Thanh Neon",
    "Nền Đen Cổ Điển",
    "BAOKARA Neon",
    "KARAOKE online",
  ];

  // --- TÌM KIẾM YOUTUBE, ĐỀ XUẤT BÀI MỚI & GIỌNG NÓI ---
  final YoutubeExplode _yt = YoutubeExplode();
  final TextEditingController _searchController = TextEditingController();
  List<Video> _searchResults = [];
  bool _isSearching = false;
  bool _isShowingSuggestions = true;
  int _suggestionBatchIndex = 0;
  int _suggestionRequestSeq = 0;
  bool _isProcessing = false;
  bool _isKaraokeMode = true;

  bool _isListening = false;
  Timer? _silenceTimer;
  Timer? _wakelockKeepAliveTimer;

  // --- ĐỘNG CƠ CA TRỰC TIẾP TRÊN ĐIỆN THOẠI & MÁY TÍNH BẢNG ---
  late final YoutubeStreamService _directStreamService =
      YoutubeStreamService(platformChannel: platform);
  VideoPlayerController? _directController;
  Map<String, dynamic>? _directCurrentSong;
  final List<Map<String, dynamic>> _directQueue = [];
  bool _isDirectLoading = false;
  String? _directErrorMsg;
  String _directQualityBadge = "";
  int _directMaxResolution = 1080;
  int _directPlayReqId = 0;
  int _directSubTab = 0; // 0: Chọn bài nhanh, 1: Hàng chờ trên máy
  bool _isDirectTabletMode = false;
  bool _tabletKeyboardSymbols = false;
  bool _showTabletKeyboard = true;
  String _tabletKeyboardLang = 'VI'; // 'VI' | 'EN' | 'ZH' | 'KO'
  final Map<String, String> _singerAvatarCache = {};
  final Set<String> _singerAvatarLoading = {};
  final Map<String, List<Video>> _searchQueryCache = {};
  final HttpClient _innertubeClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 4)
    ..idleTimeout = const Duration(seconds: 20);
  String _tabletCategory = "Gợi ý";
  String _tabletLeftView = "songs"; // 'songs' | 'queue' | 'singers' | 'genres'
  List<Map<String, dynamic>> _directFavorites = [];
  List<Map<String, dynamic>> _directHistory = [];
  List<Video> _cachedKaraokeSuggestions = [];
  List<Video> _cachedMusicSuggestions = [];
  double _directVolume = 1.0;
  bool _isDirectMuted = false;
  bool _isDirectVocalOff = false;
  bool _isSwitchingDirectVocal = false;
  Map<String, dynamic>? _directVocalSourceSong;

  bool _isDirectFullscreen = false;
  bool _showFullscreenControls = true;
  bool _showDirectStageHud = true;
  Timer? _directStageHudTimer;
  Timer? _fullscreenHudTimer;
  Timer? _liveSearchDebounce;

  // --- MÀN HÌNH CHỜ ẢNH / VIDEO KHI HẾT BÀI & KHỞI ĐỘNG (CA TRỰC TIẾP & TV) ---
  String _directIdleMode = 'default'; // 'default' | 'preset' | 'image_file' | 'video_file' | 'image_url' | 'video_url'
  String _directIdlePath = '';
  int _directIdlePresetIndex = 0;
  String _idleScreenTarget = 'tv'; // 'tv' | 'device'
  VideoPlayerController? _directIdleVideoController;
  String _globalLogoUrl = '';
  int _lastGlobalCfgTs = 0;

  // --- BẢN QUYỀN & DÙNG THỬ 1 NGÀY CHO BAOKARA REMOTE ---
  static const String _remoteLicenseDbUrl =
      "https://baokaraadmin-default-rtdb.asia-southeast1.firebasedatabase.app/remote_devices";
  String _remoteDeviceId = "ĐANG TẢI...";
  String _remoteLicenseStatus = "Đang kiểm tra...";
  String _remotePlanLabel = "Dùng thử 1 ngày";
  bool _isRemoteLicenseLocked = false;
  Timer? _remoteLicenseTimer;

  Future<void> _initRemoteLicense() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String rawId = "";
      try {
        rawId = (await platform.invokeMethod('getAndroidId'))?.toString() ?? "";
      } catch (_) {}
      if (rawId.isEmpty || rawId == "UNKNOWN_REMOTE") {
        rawId = prefs.getString('remote_fallback_uid') ?? "";
        if (rawId.isEmpty) {
          rawId = "RM_${DateTime.now().microsecondsSinceEpoch}";
          await prefs.setString('remote_fallback_uid', rawId);
        }
      }
      final bytes = utf8.encode("${rawId}SALT_ANHBAO");
      _remoteDeviceId =
          md5.convert(bytes).toString().substring(0, 6).toUpperCase();
      await _syncRemoteLicense();
      _remoteLicenseTimer?.cancel();
      _remoteLicenseTimer =
          Timer.periodic(const Duration(seconds: 15), (_) => _syncRemoteLicense());
    } catch (_) {}
  }

  DateTime? _parseRemoteExpireDate(String expStr) {
    final s = expStr.trim();
    if (s.isEmpty || s == "Vĩnh viễn") return null;
    final parsed = DateTime.tryParse(s);
    if (parsed == null) return null;
    if (!s.contains('T') && !s.contains(':')) {
      return DateTime(parsed.year, parsed.month, parsed.day, 23, 59, 59);
    }
    return parsed;
  }

  Future<void> _syncRemoteLicense() async {
    if (mounted && _isRemoteLicenseLocked) {
      setState(() => _isRemoteLicenseLocked = false);
    } else {
      _isRemoteLicenseLocked = false;
    }
    await _syncRemoteGlobalConfig();
    return;
    if (_remoteDeviceId.isEmpty || _remoteDeviceId == "ĐANG TẢI...") return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final prefs = await SharedPreferences.getInstance();
      String deviceName = "Android Phone/Tablet";
      String deviceBuild = "";
      try {
        final model = await platform.invokeMethod('getDeviceModel');
        if (model != null && model.toString().trim().isNotEmpty) {
          deviceName = model.toString().trim();
        }
        final bld = await platform.invokeMethod('getDeviceBuild');
        if (bld != null && bld.toString().trim().isNotEmpty) {
          deviceBuild = bld.toString().trim();
        }
      } catch (_) {}

      final uri = Uri.parse("$_remoteLicenseDbUrl/$_remoteDeviceId.json");
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
      final resp = await req.close().timeout(const Duration(seconds: 5));
      final body = await resp.transform(utf8.decoder).join();

      if (resp.statusCode == 200 && body.trim() != "null") {
        final data = jsonDecode(body) as Map<String, dynamic>;
        final bool lockedByAdmin = data['isLocked'] == true;
        final bool settingsLockedByAdmin = data['settingsLocked'] == true;
        final String adminSettingsPass =
            data['settingsPassword']?.toString().trim() ?? '';
        if (adminSettingsPass.isNotEmpty &&
            adminSettingsPass != _remoteSettingsPassword) {
          await prefs.setString('remote_settings_password', adminSettingsPass);
          if (mounted) {
            setState(() => _remoteSettingsPassword = adminSettingsPass);
          } else {
            _remoteSettingsPassword = adminSettingsPass;
          }
        }
        if (settingsLockedByAdmin != _isRemoteSettingsLockedByAdmin && mounted) {
          setState(() {
            _isRemoteSettingsLockedByAdmin = settingsLockedByAdmin;
            if (settingsLockedByAdmin) _isRemoteSettingsUnlocked = false;
          });
        } else {
          _isRemoteSettingsLockedByAdmin = settingsLockedByAdmin;
          if (settingsLockedByAdmin) _isRemoteSettingsUnlocked = false;
        }
        final String expStr = data['expireDate']?.toString() ?? "Vĩnh viễn";
        final bool isTrial = data['isTrial'] == true;
        final String planLabel = data['planLabel']?.toString() ??
            (expStr == "Vĩnh viễn"
                ? "Vĩnh viễn"
                : (isTrial ? "Dùng thử 1 ngày" : "Đã kích hoạt"));

        bool isExpired = false;
        if (expStr != "Vĩnh viễn") {
          final dt = _parseRemoteExpireDate(expStr);
          if (dt != null && DateTime.now().isAfter(dt)) isExpired = true;
        }

        await prefs.setString('remote_cached_expire', expStr);
        await prefs.setBool('remote_cached_locked', lockedByAdmin);
        await prefs.setBool('remote_cached_trial', isTrial);
        await prefs.setString('remote_cached_plan', planLabel);

        String statusStr;
        if (lockedByAdmin) {
          statusStr = "Đã bị khóa bởi Quản trị viên";
        } else if (isExpired) {
          statusStr = isTrial
              ? "HẾT HẠN DÙNG THỬ 1 NGÀY"
              : "ĐÃ HẾT HẠN ($expStr)";
        } else if (expStr == "Vĩnh viễn") {
          statusStr = "Vĩnh viễn";
        } else {
          final dt = _parseRemoteExpireDate(expStr);
          if (dt != null) {
            final diff = dt.difference(DateTime.now());
            statusStr = diff.inHours < 48
                ? "Còn ${diff.inHours}g ${diff.inMinutes % 60}p"
                : "Còn ${diff.inDays} ngày (${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year})";
          } else {
            statusStr = expStr;
          }
        }

        if (mounted) {
          setState(() {
            _isRemoteLicenseLocked = lockedByAdmin || isExpired;
            _remotePlanLabel = planLabel;
            _remoteLicenseStatus = statusStr;
          });
        }
      } else {
        // Máy Remote mới: tự cấp Dùng thử 1 ngày (24 giờ)
        String? savedTrialEnd = prefs.getString('remote_trial_end_iso');
        if (savedTrialEnd == null || savedTrialEnd.isEmpty) {
          savedTrialEnd =
              DateTime.now().add(const Duration(days: 1)).toIso8601String();
          await prefs.setString('remote_trial_end_iso', savedTrialEnd);
        }
        final trialDt = _parseRemoteExpireDate(savedTrialEnd);
        final bool trialExpired =
            trialDt != null && DateTime.now().isAfter(trialDt);

        final patchReq =
            await client.openUrl('PATCH', uri).timeout(const Duration(seconds: 5));
        final payloadBytes = utf8.encode(jsonEncode({
          'isLocked': false,
          'isTrial': true,
          'planLabel': 'Dùng thử 1 ngày',
          'expireDate': savedTrialEnd,
          'lastOnline': DateTime.now().toIso8601String(),
          'deviceName': deviceName,
          if (deviceBuild.isNotEmpty) 'deviceBuild': deviceBuild,
          'phone': '',
          'appType': 'remote',
        }));
        patchReq.headers.contentType = ContentType.json;
        patchReq.contentLength = payloadBytes.length;
        patchReq.add(payloadBytes);
        await patchReq.close().timeout(const Duration(seconds: 5));

        if (mounted) {
          setState(() {
            _isRemoteLicenseLocked = trialExpired;
            _remotePlanLabel = "Dùng thử 1 ngày";
            _remoteLicenseStatus = trialExpired
                ? "HẾT HẠN DÙNG THỬ 1 NGÀY"
                : "Dùng thử 1 ngày";
          });
        }
      }
    } catch (_) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final cachedLocked = prefs.getBool('remote_cached_locked') ?? false;
        final cachedExp = prefs.getString('remote_cached_expire') ??
            prefs.getString('remote_trial_end_iso');
        bool expiredOffline = false;
        if (cachedExp != null && cachedExp != "Vĩnh viễn") {
          final dt = _parseRemoteExpireDate(cachedExp);
          if (dt != null && DateTime.now().isAfter(dt)) expiredOffline = true;
        }
        if (mounted) {
          setState(() {
            _isRemoteLicenseLocked = cachedLocked || expiredOffline;
            _remotePlanLabel =
                prefs.getString('remote_cached_plan') ?? "Dùng thử 1 ngày";
            _remoteLicenseStatus =
                expiredOffline ? "HẾT HẠN DÙNG THỬ 1 NGÀY" : (cachedExp ?? "Đang hoạt động");
          });
        }
      } catch (_) {}
    } finally {
      client.close(force: true);
    }
    await _syncRemoteGlobalConfig();
  }

  Future<void> _syncRemoteGlobalConfig() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_lastGlobalCfgTs == 0) {
        _lastGlobalCfgTs = prefs.getInt('remote_global_cfg_ts') ?? 0;
      }
      final uri = Uri.parse(
          "https://baokaraadmin-default-rtdb.asia-southeast1.firebasedatabase.app/global_config.json");
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
      final resp = await req.close().timeout(const Duration(seconds: 5));
      if (resp.statusCode == 200) {
        final body = await resp.transform(utf8.decoder).join();
        if (body.trim() != "null") {
          final gc = jsonDecode(body);
          if (gc is Map) {
            final newLogo = gc['logoUrl']?.toString().trim() ?? '';
            if (newLogo != _globalLogoUrl && mounted) {
              setState(() => _globalLogoUrl = newLogo);
            } else {
              _globalLogoUrl = newLogo;
            }
            final int updatedAt =
                int.tryParse(gc['updatedAt']?.toString() ?? '0') ?? 0;
            if (updatedAt > _lastGlobalCfgTs) {
              _lastGlobalCfgTs = updatedAt;
              await prefs.setInt('remote_global_cfg_ts', updatedAt);
              final defMode = gc['defaultIdleMode']?.toString() ?? '';
              final defUrl = gc['defaultIdleUrl']?.toString().trim() ?? '';
              final defPresetIdx =
                  int.tryParse(gc['defaultIdlePresetIndex']?.toString() ?? '0') ?? 0;
              if ((defMode == 'url' || defMode == 'video_url') &&
                  defUrl.startsWith('http')) {
                await _saveDirectIdleScreen(
                    defMode == 'url' ? 'image_url' : 'video_url', defUrl);
              } else if (defMode == 'preset' || defMode == 'none') {
                await _saveDirectIdleScreen(
                  defMode == 'none' ? 'default' : 'preset',
                  '',
                  presetIndex: defPresetIdx,
                );
              } else if (defMode == 'default') {
                await _saveDirectIdleScreen('default', '');
              }
            }
          }
        }
      }
      client.close();
    } catch (_) {}
  }

  Widget _buildDynamicAppLogo({required double size, required double radius}) {
    final fallback = Image.asset(
      'assets/baokara_logo.png',
      width: size,
      height: size,
      fit: BoxFit.cover,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: _globalLogoUrl.startsWith('http')
          ? Image.network(
              _globalLogoUrl,
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => fallback,
            )
          : fallback,
    );
  }

  Widget _buildRemoteActivationLockScaffold() {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0A14),
      body: Center(
        child: Container(
          width: 340,
          margin: const EdgeInsets.all(20),
          padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 20),
          decoration: BoxDecoration(
            color: const Color(0xFF1E1E2C),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.redAccent.withOpacity(0.75), width: 1.5),
            boxShadow: [
              BoxShadow(
                color: Colors.redAccent.withOpacity(0.18),
                blurRadius: 28,
                spreadRadius: 4,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_clock_rounded,
                  color: Colors.amberAccent, size: 50),
              const SizedBox(height: 12),
              Text(
                _remoteLicenseStatus.contains("DÙNG THỬ")
                    ? "HẾT HẠN DÙNG THỬ 1 NGÀY"
                    : (_remoteLicenseStatus.contains("HẾT HẠN")
                        ? "BAOKARA REMOTE ĐÃ HẾT HẠN"
                        : "BAOKARA REMOTE ĐANG BỊ KHÓA"),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 17,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                "Vui lòng gửi mã thiết bị bên dưới cho Quản trị viên để kích hoạt theo Tháng, Năm hoặc Vĩnh viễn.",
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, fontSize: 12.5),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F0F15),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white12),
                ),
                child: Column(
                  children: [
                    const Text(
                      "MÃ THIẾT BỊ REMOTE (6 KÝ TỰ)",
                      style: TextStyle(
                        color: Colors.white54,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          _remoteDeviceId,
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 30,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 5,
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const Icon(Icons.copy_rounded,
                              color: Colors.cyanAccent, size: 20),
                          onPressed: () {
                            Clipboard.setData(
                                ClipboardData(text: _remoteDeviceId));
                            _showSnack("Đã sao chép mã: $_remoteDeviceId",
                                color: Colors.green);
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amberAccent,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: _syncRemoteLicense,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text(
                    "KIỂM TRA KÍCH HOẠT",
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _triggerLiveSearch(String rawText) {
    _liveSearchDebounce?.cancel();
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      _loadSuggestedNewSongs(shuffleQueries: false);
      return;
    }
    _liveSearchDebounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      if (_searchController.text.trim() != trimmed) return;
      if (_isDirectSingingMode && _isDirectTabletMode) {
        setState(() {
          _tabletLeftView = 'songs';
          _directSubTab = 0;
        });
      }
      _searchYouTube(trimmed, keepCurrentTab: true, keepKeyboardOpen: true);
    });
  }

  final List<Map<String, dynamic>> _karaokeChannels = [
    {
      "name": "Giọng Ca Để Đời",
      "color": Colors.redAccent,
      "image":
          "https://yt3.googleusercontent.com/ytc/AIdro_k6HIna8fF8hHhD14-b4s2P7R73s_v1v05h_S_wI7n_9g=s160-c-k-c0x00ffffff-no-rj"
    },
    {
      "name": "Karaoke Tuấn Trò",
      "color": Colors.green,
      "image":
          "https://yt3.googleusercontent.com/ytc/AIdro_nNf1D8YgO4mH5C2p2bO8o5B7Q8lO5X4Q1H2R0F=s160-c-k-c0x00ffffff-no-rj"
    },
    {
      "name": "ACV ENTERTAINMENT",
      "color": Colors.amber,
      "image":
          "https://yt3.googleusercontent.com/ytc/AIdro_k4zXpG1q6_M0yY0Z5vQ9w4vJ2gK3fQ9k_Q4Q=s160-c-k-c0x00ffffff-no-rj"
    },
    {"name": "Karaoke Nhật Nguyễn", "color": Colors.blueAccent, "image": ""},
    {"name": "KARAOKE PHỐI MỚI", "color": Colors.orangeAccent, "image": ""},
    {"name": "Hiếu Organ", "color": Colors.teal, "image": ""},
    {"name": "Đan Nguyên", "color": Colors.purpleAccent, "image": ""},
    {"name": "Karaoke Huynh Le", "color": Colors.indigo, "image": ""},
    {"name": "Nhạc Sống Thôn Quê", "color": Colors.lightGreen, "image": ""},
    {"name": "Tone Nam Karaoke", "color": Colors.cyan, "image": ""},
    {"name": "Tone Nữ Karaoke", "color": Colors.pinkAccent, "image": ""},
    {"name": "Gõ Bo Karaoke", "color": Colors.brown, "image": ""},
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _enforceKeepScreenOn();
    _wakelockKeepAliveTimer =
        Timer.periodic(const Duration(seconds: 25), (_) => _enforceKeepScreenOn());
    _directStreamService.startProxy();
    _loadSavedPreferences();
    _loadSuggestedNewSongs();
    _initRemoteLicense();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _applyOrientationForCurrentMode();
    });

    // LẮNG NGHE KẾT QUẢ TỪ LÕI NATIVE TRẢ VỀ
    platform.setMethodCallHandler((call) async {
      if (call.method == 'onSpeechPartial') {
        if (mounted) {
          setState(() {
            _searchController.text = call.arguments.toString();
          });
          _silenceTimer?.cancel();
          _silenceTimer = Timer(const Duration(milliseconds: 1500), () {
            if (_isListening) platform.invokeMethod('stopListening');
          });
        }
      } else if (call.method == 'onSpeechResult') {
        _silenceTimer?.cancel();
        if (mounted) {
          String finalWord = call.arguments.toString();
          setState(() {
            _searchController.text = finalWord;
            _isListening = false;
          });
          if (finalWord.isNotEmpty && finalWord != "Đang nghe...") {
            _searchYouTube(finalWord, keepCurrentTab: _isDirectSingingMode);
          }
        }
      } else if (call.method == 'onSpeechError') {
        _silenceTimer?.cancel();
        if (mounted) {
          setState(() => _isListening = false);
          _showSnack("❌ Không nghe rõ, sếp vui lòng đọc lại!",
              color: Colors.orange);
        }
      }
    });
  }

  void _enforceKeepScreenOn() {
    WakelockPlus.enable();
    try {
      platform.invokeMethod('keepScreenOn');
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _enforceKeepScreenOn();
      if (_searchResults.isEmpty && !_isSearching) {
        _loadSuggestedNewSongs(shuffleQueries: false);
      }
      if (_isDirectFullscreen) {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      }
      if (_currentIp.isNotEmpty) {
        if (_ws == null || _ws!.readyState != WebSocket.open) {
          _connectToIp(_currentIp, isAuto: true);
        } else {
          try {
            _ws!.add(jsonEncode({"action": "PING"}));
          } catch (_) {
            _connectToIp(_currentIp, isAuto: true);
          }
        }
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();
    _silenceTimer?.cancel();
    _directStageHudTimer?.cancel();
    _fullscreenHudTimer?.cancel();
    _wakelockKeepAliveTimer?.cancel();
    try {
      _ws?.close();
    } catch (_) {}
    _directController?.dispose();
    _directStreamService.dispose();
    _searchController.dispose();
    _yt.close();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  Future<void> _loadSavedPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final savedRes = prefs.getInt('direct_karaoke_resolution') ?? 1080;
    final savedTablet = prefs.getBool('direct_tablet_mode') ?? false;
    final savedPass = prefs.getString('remote_settings_password') ?? "0000";
    final savedTheme = (prefs.getInt('remote_theme_index') ?? 0)
        .clamp(0, _remoteThemes.length - 1);
    final savedIdleMode = prefs.getString('direct_idle_mode') ?? 'default';
    final savedIdlePath = prefs.getString('direct_idle_path') ?? '';
    List<Map<String, dynamic>> loadedFavs = [];
    List<Map<String, dynamic>> loadedHist = [];
    try {
      final rawFav = prefs.getString('direct_favorites');
      if (rawFav != null && rawFav.isNotEmpty) {
        final decoded = jsonDecode(rawFav) as List;
        loadedFavs = decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}
    try {
      final rawHist = prefs.getString('direct_history');
      if (rawHist != null && rawHist.isNotEmpty) {
        final decoded = jsonDecode(rawHist) as List;
        loadedHist = decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}
    try {
      final key = _isKaraokeMode
          ? 'cached_karaoke_suggestions_v1'
          : 'cached_music_suggestions_v1';
      final rawSug = prefs.getString(key);
      if (rawSug != null && rawSug.isNotEmpty) {
        final decoded = jsonDecode(rawSug) as List;
        final restored = <Video>[];
        for (final item in decoded) {
          if (item is Map) {
            final vid = item['id']?.toString() ?? '';
            final title = item['title']?.toString() ?? '';
            if (vid.isNotEmpty && title.isNotEmpty) {
              final durSec = (item['dur'] as num?)?.toInt();
              restored.add(Video(
                VideoId(vid),
                title,
                item['author']?.toString() ?? 'Karaoke',
                ChannelId('UC0000000000000000000000'),
                null,
                null,
                null,
                '',
                durSec != null ? Duration(seconds: durSec) : null,
                ThumbnailSet(vid),
                null,
                const Engagement(0, null, null),
                false,
              ));
            }
          }
        }
        if (restored.isNotEmpty) {
          if (_isKaraokeMode) {
            _cachedKaraokeSuggestions = restored;
          } else {
            _cachedMusicSuggestions = restored;
          }
          if (mounted && _searchResults.isEmpty) {
            setState(() {
              _searchResults = restored;
              _isSearching = false;
            });
          }
        }
      }
    } catch (_) {}
    if (mounted) {
      setState(() {
        _directMaxResolution = savedRes;
        _isDirectTabletMode = savedTablet;
        _remoteSettingsPassword = savedPass;
        _remoteThemeIndex = savedTheme;
        _directFavorites = loadedFavs;
        _directHistory = loadedHist;
        _directIdleMode = savedIdleMode;
        _directIdlePath = savedIdlePath;
        _directIdlePresetIndex =
            (prefs.getInt('direct_idle_preset_idx') ?? 0)
                .clamp(0, _tvWallpaperPresetNames.length - 1);
      });
      _applyOrientationForCurrentMode();
      _initOrRefreshDirectIdleVideo();
    }
    String? savedIp = _sanitizeIpInput(prefs.getString('saved_tv_ip') ?? '');
    if (savedIp != null && savedIp.isNotEmpty) {
      if (mounted) setState(() => _currentIp = savedIp);
      _connectToIp(savedIp, isAuto: true);
    }
  }

  void _revealDirectStageHud() {
    _directStageHudTimer?.cancel();
    if (mounted && !_showDirectStageHud) {
      setState(() => _showDirectStageHud = true);
    }
    _directStageHudTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _showDirectStageHud) {
        setState(() => _showDirectStageHud = false);
      }
    });
  }

  void _toggleKaraokeMusicMode() {
    setState(() {
      _isKaraokeMode = !_isKaraokeMode;
      _tabletCategory = _isKaraokeMode ? "Karaoke" : "Music";
    });
    final q = _searchController.text.trim();
    if (q.isNotEmpty) {
      _searchYouTube(q, keepCurrentTab: _isDirectSingingMode);
    } else {
      _loadSuggestedNewSongs(shuffleQueries: false);
    }
  }

  bool _isDirectFavorite(String videoId) {
    return _directFavorites.any((e) => e['id']?.toString() == videoId);
  }

  Future<void> _toggleDirectFavorite(Map<String, dynamic> song) async {
    final id = song['id']?.toString() ?? '';
    if (id.isEmpty) return;
    final exists = _isDirectFavorite(id);
    setState(() {
      if (exists) {
        _directFavorites.removeWhere((e) => e['id']?.toString() == id);
      } else {
        _directFavorites.insert(0, Map<String, dynamic>.from(song));
      }
    });
    _showSnack(
      exists ? "💔 Đã bỏ khỏi Yêu thích" : "❤️ Đã thêm vào Yêu thích",
      color: exists ? Colors.orange : Colors.pinkAccent,
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('direct_favorites', jsonEncode(_directFavorites));
    } catch (_) {}
  }

  Future<void> _recordDirectHistory(Map<String, dynamic> song) async {
    final id = song['id']?.toString() ?? '';
    if (id.isEmpty) return;
    setState(() {
      _directHistory.removeWhere((e) => e['id']?.toString() == id);
      _directHistory.insert(0, Map<String, dynamic>.from(song));
      if (_directHistory.length > 40) {
        _directHistory = _directHistory.sublist(0, 40);
      }
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('direct_history', jsonEncode(_directHistory));
    } catch (_) {}
  }

  void _applyOrientationForCurrentMode() {
    if (_isDirectFullscreen) return;
    if (_showModeSelector) {
      // Màn hình chủ: tự động xoay chiều dọc và ngang
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      return;
    }
    if (_isDirectSingingMode && _isDirectTabletMode) {
      // Chế độ Máy tính bảng: khóa xoay dọc (chỉ cho phép ngang)
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      // Chế độ Điện thoại (và chọn bài TV): khóa xoay ngang (chỉ cho phép dọc)
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    }
  }

  Future<void> _setDirectTabletMode(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('direct_tablet_mode', enabled);
    if (!mounted) return;
    setState(() => _isDirectTabletMode = enabled);
    _applyOrientationForCurrentMode();
  }

  String _formatResolutionLabel(int res) {
    if (res <= 0) return "Auto";
    if (res >= 2160) return "4K";
    if (res >= 1080) return "1080p";
    if (res >= 720) return "720p";
    return "480p";
  }

  String _activeResolutionSearchTag() {
    final res = _isDirectSingingMode ? _directMaxResolution : _tvMaxResolution;
    if (res <= 0) return "";
    if (res >= 2160) return "4k";
    if (res >= 1080) return "1080p";
    if (res >= 720) return "720p";
    return "480p";
  }

  Future<void> _applyResolutionSelection(int r, {required bool forTv}) async {
    if (forTv) {
      setState(() {
        _tvMaxResolution = r;
        _cachedKaraokeSuggestions = [];
        _cachedMusicSuggestions = [];
      });
      _pushTvSettingsUpdate({'maxResolution': r});
    } else {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('direct_karaoke_resolution', r);
      if (mounted) {
        setState(() {
          _directMaxResolution = r;
          _cachedKaraokeSuggestions = [];
          _cachedMusicSuggestions = [];
        });
      }
      if (_isConnected) {
        setState(() => _tvMaxResolution = r);
        _pushTvSettingsUpdate({'maxResolution': r});
      }
    }
    final q = _searchController.text.trim();
    if (q.isNotEmpty) {
      _searchYouTube(q, keepCurrentTab: _isDirectSingingMode);
    } else {
      _loadSuggestedNewSongs(shuffleQueries: false);
    }
  }

  Future<void> _showQuickResolutionDialog({required bool forTv}) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final int currentRes = forTv ? _tvMaxResolution : _directMaxResolution;
    const options = [
      {'res': 0, 'label': 'Auto (Tự động)', 'color': Colors.cyanAccent},
      {'res': 2160, 'label': '4K Ultra HD (2160p)', 'color': Colors.amberAccent},
      {'res': 1080, 'label': 'Full HD (1080p)', 'color': Colors.greenAccent},
      {'res': 720, 'label': 'HD (720p)', 'color': Colors.cyanAccent},
      {'res': 480, 'label': 'SD (480p)', 'color': Colors.white70},
    ];
    await showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1E1336),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.purpleAccent.withOpacity(0.45)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  forTv ? "Độ Phân Giải TV" : "Chọn Độ Phân Giải",
                  style: const TextStyle(
                    color: Colors.amberAccent,
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                const Divider(color: Colors.white12, height: 1),
                const SizedBox(height: 6),
                ...options.map((o) {
                  final int r = o['res'] as int;
                  final bool selected = r <= 0
                      ? currentRes <= 0
                      : (r >= 2160
                          ? currentRes >= 2160
                          : (r <= 480
                              ? (currentRes > 0 && currentRes <= 480)
                              : currentRes == r));
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    tileColor: selected
                        ? Colors.purpleAccent.withOpacity(0.22)
                        : Colors.transparent,
                    leading: Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.hd_outlined,
                      color: selected
                          ? (o['color'] as Color)
                          : Colors.white54,
                      size: 20,
                    ),
                    title: Text(
                      o['label'] as String,
                      style: TextStyle(
                        color: selected ? Colors.white : Colors.white70,
                        fontSize: 13.5,
                        fontWeight:
                            selected ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                    onTap: () async {
                      Navigator.pop(ctx);
                      await _applyResolutionSelection(r, forTv: forTv);
                      _showSnack(
                        forTv
                            ? "✨ Độ nét TV: ${o['label']}"
                            : "✨ Độ phân giải: ${o['label']}",
                        color: Colors.purple,
                      );
                    },
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _toggleDirectResolution() async {
    final nextRes = _directMaxResolution >= 1080 ? 720 : 1080;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('direct_karaoke_resolution', nextRes);
    if (!mounted) return;
    setState(() => _directMaxResolution = nextRes);
    _showSnack(
      nextRes >= 1080
          ? "✨ Chế độ Ca trực tiếp: Full HD 1080p (Siêu nét)"
          : "✨ Chế độ Ca trực tiếp: HD 720p (Tiết kiệm mạng)",
      color: Colors.purple,
    );
  }

  // HÀM GỌI XUỐNG KOTLIN ĐỂ MỞ MIC
  void _toggleMicrophone() async {
    FocusManager.instance.primaryFocus?.unfocus();

    if (_isListening) {
      _silenceTimer?.cancel();
      platform.invokeMethod('stopListening');
      return;
    }

    var micStatus = await Permission.microphone.request();
    if (!micStatus.isGranted) {
      _showSnack("❌ Sếp chưa cấp quyền Micro!", color: Colors.redAccent);
      return;
    }

    try {
      setState(() {
        _isListening = true;
        _searchController.text = "Đang nghe...";
      });

      _silenceTimer?.cancel();
      _silenceTimer = Timer(const Duration(seconds: 5), () {
        if (_isListening) platform.invokeMethod('stopListening');
      });

      await platform.invokeMethod('startListening');
    } catch (e) {
      setState(() => _isListening = false);
      _showSnack("❌ Máy không hỗ trợ bộ Giọng nói Google!",
          color: Colors.redAccent);
    } finally {
      Future.delayed(const Duration(seconds: 4), () {
        if (!_isListening && _directController != null) {
          _directController!.setVolume(_isDirectMuted ? 0.0 : _directVolume);
        }
      });
    }
  }

  // ===========================================================================
  // PHẦN 1: GIAO TIẾP ĐIỀU KHIỂN TIVI QUA WEBSOCKET
  // ===========================================================================

  static String? _sanitizeIpInput(String raw) {
    String cleaned = raw.trim();
    if (cleaned.isEmpty) return null;
    cleaned =
        cleaned.replaceFirst(RegExp(r'^wss?://', caseSensitive: false), '');
    if (cleaned.contains('://')) return null;
    cleaned = cleaned.split('/').first.split(':').first.trim();
    final ipv4Regex = RegExp(r'^(\d{1,3}\.){3}\d{1,3}$');
    if (!ipv4Regex.hasMatch(cleaned)) return null;
    return cleaned;
  }

  Future<bool> _connectToIp(String rawIp, {bool isAuto = false}) async {
    final ip = _sanitizeIpInput(rawIp);
    if (ip == null || ip.isEmpty) {
      if (!isAuto && mounted) {
        _showSnack("❌ Địa chỉ IP Tivi không hợp lệ!", color: Colors.orange);
      }
      return false;
    }
    if (_isConnecting && ip == _currentIp) return false;

    _isConnecting = true;
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    final oldWs = _ws;
    _ws = null;
    try {
      await oldWs?.close();
    } catch (_) {}

    if (!isAuto) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('saved_tv_ip', ip);
      if (mounted) {
        setState(() {
          _currentIp = ip;
          _isConnected = false;
        });
      }
    }

    try {
      final ws = await WebSocket.connect('ws://$ip:8989')
          .timeout(const Duration(seconds: 4));
      ws.pingInterval = const Duration(seconds: 4);
      _ws = ws;
      _isConnecting = false;

      if (mounted) {
        final wasConnected = _isConnected;
        setState(() {
          _currentIp = ip;
          _isConnected = true;
        });
        if (!isAuto || !wasConnected) {
          _showSnack("🟢 Đã nối Tivi thành công", color: Colors.green);
        }
        _syncCurrentDirectStateToTv();
      }

      ws.listen(
        (message) {
          if (!mounted) return;
          if (!_isConnected) {
            setState(() => _isConnected = true);
          }
          try {
            final data = jsonDecode(message.toString());
            if (data['action'] == 'SYNC_PLAYLIST') {
              final incomingCurrent = data['current'];
              final prevId = _currentSong?['id']?.toString();
              final nextId = incomingCurrent is Map
                  ? incomingCurrent['id']?.toString()
                  : null;
              setState(() {
                if (nextId != prevId) {
                  _tvIsPaused = false;
                }
                _currentSong = incomingCurrent;
                _queue = data['queue'] ?? [];
                if (data.containsKey('vocalOff')) {
                  _tvVocalOff = data['vocalOff'] == true;
                }
              });
            } else if (data['action'] == 'SYNC_SETTINGS') {
              final s = data['settings'];
              if (s is Map) {
                setState(() {
                  _tvGreetingText =
                      s['greetingText']?.toString() ?? _tvGreetingText;
                  _tvGreetingSpeed =
                      (s['greetingSpeed'] as num?)?.toDouble() ??
                          _tvGreetingSpeed;
                  _tvGreetingSize =
                      (s['greetingSize'] as num?)?.toDouble() ??
                          _tvGreetingSize;
                  _tvGreetingColor = ((s['greetingColor'] as num?)?.toInt() ??
                          _tvGreetingColor)
                      .clamp(0, _tvMarqueePalette.length - 1);
                  _tvSongSpeed =
                      (s['songSpeed'] as num?)?.toDouble() ?? _tvSongSpeed;
                  _tvSongSize =
                      (s['songSize'] as num?)?.toDouble() ?? _tvSongSize;
                  _tvSongColor =
                      ((s['songColor'] as num?)?.toInt() ?? _tvSongColor)
                          .clamp(0, _tvMarqueePalette.length - 1);
                  _tvMaxResolution =
                      (s['maxResolution'] as num?)?.toInt() ?? _tvMaxResolution;
                  _tvAutoStartOnBoot = s['autoStartOnBoot'] == true;
                  if (s.containsKey('scoringEnabled')) {
                    _tvScoringEnabled = s['scoringEnabled'] == true;
                  }
                  if (s.containsKey('showRecommendations')) {
                    _tvShowRecommendations = s['showRecommendations'] == true;
                  }
                  if (s.containsKey('showSearchControls')) {
                    _tvShowSearchControls = s['showSearchControls'] == true;
                  }
                  _tvWallpaperMode =
                      s['wallpaperMode']?.toString() ?? _tvWallpaperMode;
                  _tvWallpaperPresetIndex =
                      ((s['wallpaperPresetIndex'] as num?)?.toInt() ??
                              _tvWallpaperPresetIndex)
                          .clamp(0, _tvWallpaperPresetNames.length - 1);
                  _tvWallpaperCustomValue =
                      s['wallpaperCustomValue']?.toString() ?? '';
                  if (s.containsKey('vocalOff')) {
                    _tvVocalOff = s['vocalOff'] == true;
                  }
                });
              }
            }
          } catch (_) {}
        },
        onDone: () {
          if (_ws == ws) _handleDisconnect();
        },
        onError: (_) {
          if (_ws == ws) _handleDisconnect();
        },
        cancelOnError: false,
      );

      try {
        ws.add(jsonEncode({"action": "PING"}));
      } catch (_) {}

      _heartbeatTimer = Timer.periodic(const Duration(seconds: 5), (t) {
        if (_ws == ws && ws.readyState == WebSocket.open) {
          try {
            ws.add(jsonEncode({"action": "PING"}));
          } catch (_) {
            _handleDisconnect();
          }
        }
      });
      return true;
    } catch (e) {
      _isConnecting = false;
      if (!isAuto && mounted) {
        _showSnack("❌ Không kết nối được Tivi ($ip)!", color: Colors.redAccent);
      }
      _handleDisconnect();
      return false;
    }
  }

  void _handleDisconnect() {
    _isConnecting = false;
    if (!mounted) return;
    setState(() => _isConnected = false);
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 4), () {
      if (!_isConnected && _currentIp.isNotEmpty) {
        _connectToIp(_currentIp, isAuto: true);
      }
    });
  }

  Future<bool> _sendCommandToTv(Map<String, dynamic> payload,
      {bool showMenuIfDisconnected = true}) async {
    if (_ws == null || _ws!.readyState != WebSocket.open) {
      if (_currentIp.isNotEmpty) {
        final reconnected = await _connectToIp(_currentIp, isAuto: true);
        if (!reconnected) {
          if (showMenuIfDisconnected && mounted) _showConnectionMenu();
          return false;
        }
      } else {
        if (showMenuIfDisconnected && mounted) _showConnectionMenu();
        return false;
      }
    }

    try {
      final encoded = jsonEncode(payload);
      bool sentAny = false;
      if (_ws != null && _ws!.readyState == WebSocket.open) {
        _ws!.add(encoded);
        sentAny = true;
      }
      final deadIps = <String>[];
      _extraTvSockets.forEach((ip, sock) {
        if (sock.readyState == WebSocket.open) {
          try {
            sock.add(encoded);
            sentAny = true;
          } catch (_) {
            deadIps.add(ip);
          }
        } else {
          deadIps.add(ip);
        }
      });
      for (final ip in deadIps) {
        _extraTvSockets.remove(ip);
      }
      if (sentAny) return true;
      return false;
    } catch (_) {
      _handleDisconnect();
      if (_currentIp.isNotEmpty) {
        final reconnected = await _connectToIp(_currentIp, isAuto: true);
        if (reconnected && _ws != null && _ws!.readyState == WebSocket.open) {
          try {
            _ws!.add(jsonEncode(payload));
            return true;
          } catch (_) {}
        }
      }
      if (showMenuIfDisconnected && mounted) {
        _showSnack("❌ Mất kết nối với Tivi, vui lòng kết nối lại!",
            color: Colors.redAccent);
      }
      return false;
    }
  }

  Future<String?> _detectWifiLanIp() async {
    String? fallbackIp;
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.IPv4,
    );
    for (final iface in interfaces) {
      final name = iface.name.toLowerCase();
      if (name.contains('rmnet') ||
          name.contains('ccmni') ||
          name.contains('pdp') ||
          name.contains('tun') ||
          name.contains('ppp') ||
          name.contains('dummy')) {
        continue;
      }
      for (final addr in iface.addresses) {
        final ip = addr.address;
        if (name.contains('wlan') ||
            name.contains('wifi') ||
            name.contains('en') ||
            name.contains('eth')) {
          return ip;
        }
        if (ip.startsWith('192.168.') ||
            ip.startsWith('172.') ||
            ip.startsWith('10.')) {
          fallbackIp ??= ip;
        }
      }
    }
    return fallbackIp;
  }

  Future<bool> _connectAdditionalTvIp(String rawIp) async {
    final ip = _sanitizeIpInput(rawIp);
    if (ip == null || ip.isEmpty) return false;
    if (ip == _currentIp && _ws != null && _ws!.readyState == WebSocket.open) {
      return true;
    }
    final existing = _extraTvSockets[ip];
    if (existing != null && existing.readyState == WebSocket.open) {
      return true;
    }
    try {
      final ws = await WebSocket.connect('ws://$ip:8989')
          .timeout(const Duration(seconds: 4));
      ws.pingInterval = const Duration(seconds: 4);
      _extraTvSockets[ip] = ws;
      ws.listen(
        (_) {},
        onDone: () {
          _extraTvSockets.remove(ip);
          if (mounted) setState(() {});
        },
        onError: (_) {
          _extraTvSockets.remove(ip);
          if (mounted) setState(() {});
        },
        cancelOnError: false,
      );
      if (mounted) setState(() => _isConnected = true);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _showMultiTvPickerDialog(List<String> foundIps) async {
    if (!mounted) return;
    final selected = <String>{
      if (_currentIp.isNotEmpty && _ws != null && _ws!.readyState == WebSocket.open)
        _currentIp,
      ..._extraTvSockets.keys,
    };
    if (selected.isEmpty && foundIps.isNotEmpty) {
      selected.add(foundIps.first);
    }
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          return Dialog(
            backgroundColor: const Color(0xFF1E1336),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: Colors.purpleAccent.withOpacity(0.45)),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340, maxHeight: 420),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          "Tìm thấy ${foundIps.length} Tivi",
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            setDlgState(() {
                              if (selected.length == foundIps.length) {
                                selected.clear();
                              } else {
                                selected
                                  ..clear()
                                  ..addAll(foundIps);
                              }
                            });
                          },
                          child: Text(
                            selected.length == foundIps.length
                                ? "Bỏ chọn"
                                : "Chọn tất cả",
                            style: const TextStyle(
                                color: Colors.cyanAccent, fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                    const Divider(color: Colors.white12, height: 1),
                    const SizedBox(height: 6),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: foundIps.length,
                        itemBuilder: (_, i) {
                          final ip = foundIps[i];
                          final isSel = selected.contains(ip);
                          return CheckboxListTile(
                            dense: true,
                            value: isSel,
                            activeColor: Colors.greenAccent,
                            checkColor: Colors.black,
                            secondary: const Icon(Icons.tv_rounded,
                                color: Colors.amberAccent, size: 22),
                            title: Text(
                              "Baokara TV ($ip)",
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.bold),
                            ),
                            onChanged: (v) {
                              setDlgState(() {
                                if (v == true) {
                                  selected.add(ip);
                                } else {
                                  selected.remove(ip);
                                }
                              });
                            },
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.green),
                        onPressed: selected.isEmpty
                            ? null
                            : () async {
                                Navigator.pop(ctx);
                                final list = selected.toList();
                                final primaryIp = list.first;
                                // Ngắt các TV không còn được chọn
                                final toClose = _extraTvSockets.keys
                                    .where((k) => !selected.contains(k))
                                    .toList();
                                for (final k in toClose) {
                                  try {
                                    await _extraTvSockets.remove(k)?.close();
                                  } catch (_) {}
                                }
                                await _connectToIp(primaryIp);
                                for (int i = 1; i < list.length; i++) {
                                  await _connectAdditionalTvIp(list[i]);
                                }
                                if (mounted && list.length > 1) {
                                  _showSnack(
                                    "🟢 Đã kết nối đồng thời ${list.length} Tivi!",
                                    color: Colors.green,
                                  );
                                }
                              },
                        icon: const Icon(Icons.link, size: 17),
                        label: Text(
                          "Kết nối ${selected.length} Tivi đã chọn",
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _autoScanNetwork() async {
    _showSnack("⏳ Đang dò tìm các Tivi trong mạng Wi-Fi...", color: Colors.blue);
    try {
      final myIp = await _detectWifiLanIp();
      if (myIp == null) {
        _showSnack("❌ Điện thoại chưa kết nối Wi-Fi!", color: Colors.orange);
        return;
      }
      final String subnet = myIp.substring(0, myIp.lastIndexOf('.'));
      final List<String> foundIps = [];

      for (int i = 1; i <= 254; i += 64) {
        final List<Future<void>> checks = [];
        final int end = (i + 63 > 254) ? 254 : i + 63;
        for (int j = i; j <= end; j++) {
          final candidateIp = '$subnet.$j';
          if (candidateIp == myIp) continue;
          checks.add(Socket.connect(candidateIp, 8989,
                  timeout: const Duration(milliseconds: 450))
              .then((s) {
            s.destroy();
            if (!foundIps.contains(candidateIp)) {
              foundIps.add(candidateIp);
            }
          }).catchError((_) {}));
        }
        await Future.wait(checks);
      }

      if (foundIps.isEmpty) {
        _showSnack("❌ Không tìm thấy Tivi nào cùng mạng Wi-Fi!",
            color: Colors.orange);
      } else {
        await _showMultiTvPickerDialog(foundIps);
      }
    } catch (_) {}
  }

  Duration? _parseYoutubeDurationText(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parts = raw.trim().split(':').map(int.tryParse).toList();
    if (parts.any((e) => e == null)) return null;
    if (parts.length == 2) {
      return Duration(minutes: parts[0]!, seconds: parts[1]!);
    }
    if (parts.length == 3) {
      return Duration(
          hours: parts[0]!, minutes: parts[1]!, seconds: parts[2]!);
    }
    return null;
  }

  List<Video> _extractVideosFromInnertubeJson(dynamic node) {
    final results = <Video>[];
    final seen = <String>{};

    void walk(dynamic cur) {
      if (cur is Map) {
        final vr = cur['videoRenderer'];
        if (vr is Map) {
          final id = vr['videoId']?.toString() ?? '';
          if (id.isNotEmpty && seen.add(id)) {
            final runs = vr['title']?['runs'];
            final title = (runs is List && runs.isNotEmpty)
                ? (runs.first['text']?.toString() ?? '')
                : (vr['title']?['simpleText']?.toString() ?? '');
            final ownerRuns = vr['ownerText']?['runs'];
            final author = (ownerRuns is List && ownerRuns.isNotEmpty)
                ? (ownerRuns.first['text']?.toString() ?? '')
                : '';
            final durStr = vr['lengthText']?['simpleText']?.toString();
            final dur = _parseYoutubeDurationText(durStr);
            if (title.isNotEmpty && (dur == null || dur.inSeconds > 30)) {
              results.add(
                Video(
                  VideoId(id),
                  title,
                  author,
                  ChannelId('UC_x5XG1OV2P6uZZ5FSM9Ttw'),
                  null,
                  null,
                  null,
                  '',
                  dur ?? const Duration(minutes: 4),
                  ThumbnailSet(id),
                  const [],
                  const Engagement(0, 0, 0),
                  false,
                ),
              );
            }
          }
        }
        for (final v in cur.values) {
          walk(v);
        }
      } else if (cur is List) {
        for (final v in cur) {
          walk(v);
        }
      }
    }

    walk(node);
    return results;
  }

  Future<List<Video>> _fastYouTubeSearch(String query) async {
    final cacheKey = query.trim().toLowerCase();
    final cached = _searchQueryCache[cacheKey];
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    try {
      final uri = Uri.parse(
          'https://www.youtube.com/youtubei/v1/search?prettyPrint=false');
      final req = await _innertubeClient
          .postUrl(uri)
          .timeout(const Duration(seconds: 6));
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      );
      req.write(jsonEncode({
        'context': {
          'client': {
            'clientName': 'WEB',
            'clientVersion': '2.20250214.01.00',
            'hl': 'vi',
            'gl': 'VN',
          },
        },
        'query': query,
      }));
      final resp = await req.close().timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final body = await utf8.decoder
            .bind(resp)
            .join()
            .timeout(const Duration(seconds: 6));
        final jsonMap = jsonDecode(body);
        final fastList = _extractVideosFromInnertubeJson(jsonMap);
        if (fastList.isNotEmpty) {
          if (_searchQueryCache.length > 60) {
            _searchQueryCache.remove(_searchQueryCache.keys.first);
          }
          _searchQueryCache[cacheKey] = fastList;
          return fastList;
        }
      }
    } catch (_) {}

    try {
      final fallback =
          await _yt.search.search(query).timeout(const Duration(seconds: 8));
      final list = fallback
          .where((v) => v.duration == null || v.duration!.inSeconds > 30)
          .toList();
      if (list.isNotEmpty) {
        if (_searchQueryCache.length > 60) {
          _searchQueryCache.remove(_searchQueryCache.keys.first);
        }
        _searchQueryCache[cacheKey] = list;
      }
      return list;
    } catch (_) {
      return <Video>[];
    }
  }

  /// Tự động đề xuất danh sách bài hát Karaoke mới khi mở app (hoặc khi bấm đổi gợi ý)
  Future<void> _loadSuggestedNewSongs({bool shuffleQueries = false}) async {
    final int reqSeq = ++_suggestionRequestSeq;
    final year = DateTime.now().year;
    final suggestionPools = _isKaraokeMode
        ? [
            [
              "karaoke nhạc mới nhất $year tuyển chọn",
              "karaoke bolero trữ tình mới hay nhất $year",
            ],
            [
              "karaoke nhạc trẻ mới ra hay nhất $year",
              "karaoke song ca nhạc sống mới nhất $year",
            ],
            [
              "karaoke hit mới thịnh hành $year",
              "karaoke nhạc vàng bolero phối mới $year",
            ],
          ]
        : [
            [
              "nhạc trẻ mới nhất $year official mv",
              "nhạc bolero trữ tình mới hay nhất $year",
            ],
            [
              "nhạc việt mới ra hay nhất $year",
              "nhạc trữ tình song ca hay nhất $year",
            ],
            [
              "nhạc hit mới thịnh hành $year",
              "liên khúc nhạc vàng bolero hay nhất $year",
            ],
          ];

    if (shuffleQueries) {
      _suggestionBatchIndex =
          (_suggestionBatchIndex + 1) % suggestionPools.length;
    }
    final pair = suggestionPools[_suggestionBatchIndex];
    final resTag = _activeResolutionSearchTag();
    final q0 = resTag.isNotEmpty ? "${pair[0]} $resTag" : pair[0];
    final q1 = resTag.isNotEmpty ? "${pair[1]} $resTag" : pair[1];
    final fallbackPair = _isKaraokeMode
        ? const [
            "karaoke nhạc trẻ bolero hay nhất",
            "karaoke nhạc sống trữ tình chọn lọc",
          ]
        : const [
            "nhạc trẻ bolero hay nhất",
            "liên khúc nhạc trữ tình hay nhất",
          ];
    final cached =
        _isKaraokeMode ? _cachedKaraokeSuggestions : _cachedMusicSuggestions;

    if (mounted) {
      setState(() {
        _isShowingSuggestions = true;
        if (!shuffleQueries && cached.isNotEmpty) {
          _searchResults = cached;
          _isSearching = false;
        } else {
          _isSearching = true;
        }
      });
    }

    for (int attempt = 0; attempt < 3; attempt++) {
      if (reqSeq != _suggestionRequestSeq) return;
      final useQ0 = attempt == 0 ? q0 : fallbackPair[0];
      final useQ1 = attempt == 0 ? q1 : fallbackPair[1];
      try {
        final resultsList = await Future.wait([
          _fastYouTubeSearch(useQ0).catchError((_) => <Video>[]),
          _fastYouTubeSearch(useQ1).catchError((_) => <Video>[]),
        ]);
        if (reqSeq != _suggestionRequestSeq) return;

        final seenIds = <String>{};
        final combined = <Video>[];
        final maxLen = resultsList[0].length > resultsList[1].length
            ? resultsList[0].length
            : resultsList[1].length;

        for (int i = 0; i < maxLen; i++) {
          for (final list in resultsList) {
            if (i < list.length) {
              final v = list[i];
              if (seenIds.add(v.id.value)) {
                combined.add(v);
              }
            }
          }
        }

        final filtered = _isKaraokeMode
            ? combined
                .where((v) => _isLikelyKaraokeTitle(v.title, v.author))
                .toList()
            : combined
                .where((v) => !_isLikelyKaraokeTitle(v.title, v.author))
                .toList();
        final finalList =
            (filtered.isNotEmpty ? filtered : combined).take(30).toList();

        if (finalList.isNotEmpty) {
          if (_isKaraokeMode) {
            _cachedKaraokeSuggestions = finalList;
          } else {
            _cachedMusicSuggestions = finalList;
          }
          unawaited(() async {
            try {
              final prefs = await SharedPreferences.getInstance();
              final key = _isKaraokeMode
                  ? 'cached_karaoke_suggestions_v1'
                  : 'cached_music_suggestions_v1';
              final data = finalList
                  .map((v) => {
                        'id': v.id.value,
                        'title': v.title,
                        'author': v.author,
                        if (v.duration != null) 'dur': v.duration!.inSeconds,
                      })
                  .toList();
              await prefs.setString(key, jsonEncode(data));
            } catch (_) {}
          }());
          if (mounted &&
              reqSeq == _suggestionRequestSeq &&
              _searchController.text.trim().isEmpty) {
            setState(() {
              _searchResults = finalList;
              _isSearching = false;
            });
          }
          return;
        }
      } catch (_) {}
      if (attempt < 2) {
        await Future.delayed(Duration(milliseconds: attempt == 0 ? 300 : 800));
      }
    }

    if (mounted && reqSeq == _suggestionRequestSeq) {
      setState(() {
        if (_searchResults.isEmpty && cached.isNotEmpty) {
          _searchResults = cached;
        }
        _isSearching = false;
      });
    }
  }

  static const Map<String, String> _vietnameseSongInitialsMap = {
    'cdxed': 'Con Đường Xưa Em Đi',
    'stth': 'Sầu Tím Thiệp Hồng',
    'hkmcd': 'Hai Kỷ Niệm Một Chuyến Đi',
    'vdmttnt': 'Về Đâu Mái Tóc Người Thương',
    'mxdce': 'Mùa Xuân Đó Có Em',
    'xncnv': 'Xuân Này Con Không Về',
    'tecvsl': 'Tìm Em Câu Ví Sông Lam',
    'dmct': 'Đắp Mộ Cuộc Tình',
    'vlmb': 'Vùng Lá Me Bay',
    'nltx': 'Nối Lại Tình Xưa',
    'gctt': 'Gõ Cửa Trái Tim',
    'tpb': 'Thành Phố Buồn',
    'ntmd': 'Người Tình Mùa Đông',
    'lgha': 'Lại Gần Hôn Anh',
    'elkt': 'E Là Không Thể',
    'atnn': 'Anh Thôi Nhân Nhượng',
    'cdns': 'Cắt Đôi Nỗi Sầu',
    'ecnhq': 'Em Của Ngày Hôm Qua',
    'dp': 'Duyên Phận',
    'nkcm': 'Nhật Ký Của Mẹ',
    'ctvl': 'Cô Thắm Về Làng',
    'thst': 'Thiệp Hồng Sai Tên',
    'hbl': 'Hoa Bằng Lăng',
    'cnna': 'Chờ Người Nơi Ấy',
    'hvnt': 'Hỏi Vợ Ngoại Thành',
    'tdp': 'Tình Đơn Phương',
    'slb': 'Sầu Lẻ Bóng',
    'dthm': 'Đồi Thông Hai Mộ',
    'chh': 'Chuyện Hẹn Hò',
    'clbt': 'Chiều Lên Bản Thượng',
    'cthh': 'Chuyến Tàu Hoàng Hôn',
    'nnca': 'Nơi Này Có Anh',
    'atnhlt': 'Ánh Trăng Nói Hộ Lòng Tôi',
    'vnt': 'Vợ Người Ta',
    'bp': 'Bạc Phận',
    'hn': 'Hồng Nhan',
    'sg': 'Sóng Gió',
    'bdd': 'Bông Điên Điển',
    'cd': 'Chờ Đông',
    'tnnm': 'Thương Nhau Ngày Mưa',
    'btd': 'Bến Thượng Hải',
    'bth': 'Bến Thượng Hải',
    'lcb': 'Lệ Đá',
    'ld': 'Lệ Đá',
    'ctb': 'Chiều Tây Đô',
    'ctd': 'Chiều Tây Đô',
    'ntn': 'Người Tình Non',
    'hht': 'Hoa Trinh Nữ',
    'htn': 'Hoa Trinh Nữ',
    'kbb': 'Khóc Thầm',
    'kt': 'Khóc Thầm',
    'mc': 'Mưa Chiều Kỷ Niệm',
    'mckn': 'Mưa Chiều Kỷ Niệm',
    'nb': 'Nỗi Buồn Hoa Phượng',
    'nbhp': 'Nỗi Buồn Hoa Phượng',
    'pt': 'Phận Tơ Tằm',
    'ptt': 'Phận Tơ Tằm',
    'ql': 'Qua Lối Nhỏ',
    'qln': 'Qua Lối Nhỏ',
    'st': 'Sương Trắng Miền Quê Ngoại',
    'stmqn': 'Sương Trắng Miền Quê Ngoại',
    'tbd': 'Tình Bơ Vơ',
    'tbv': 'Tình Bơ Vơ',
    'tcn': 'Tình Cha',
    'tc': 'Tình Cha',
    'tm': 'Tình Mẹ',
    'vcd': 'Về Quê Ngoại',
    'vqn': 'Về Quê Ngoại',
    'xtt': 'Xin Trả Nợ Người',
    'txnc': 'Tình Xưa Nghĩa Cũ',
    'tinhxuanghiacu': 'Tình Xưa Nghĩa Cũ',
    'nclt': 'Người Có Lỗi Thế',
    'cdmn': 'Chuyện Đêm Mưa Nhớ',
    'dmtc': 'Đắp Mộ Cuộc Tình',
    'lbt': 'Lệ Buồn Tình',
    'lvd': 'Lâu Đài Tình Ái',
    'cnt': 'Còn Nỗi Sầu',
    'ctdx': 'Chuyến Tàu Hoàng Hôn',
    'cbl': 'Con Đường Xưa Em Đi',
    'vbl': 'Về Đâu Mái Tóc Người Thương',
    'nnt': 'Ngô Nghê Tình',
    'ndnp': 'Nửa Đêm Ngoài Phố',
    'thn': 'Thành Phố Buồn',
    'tln': 'Tình Lỡ',
    'dtn': 'Đêm Tâm Sự',
    'dtdn': 'Đêm Tiền Đồn',
    'dbtl': 'Đêm Buồn Tỉnh Lẻ',
    'csg': 'Chiều Sân Ga',
    'tlbl': 'Trả Lại Bằng Lăng',
    'nxan': 'Ngày Xưa Anh Nói',
    'hmvv': 'Hạt Mưa Vương Vấn',
    'kb': 'Không Buông',
    'egm': 'Em Gái Mưa',
    'ctcht': 'Chúng Ta Của Hiện Tại',
    'cadsv': 'Chắc Ai Đó Sẽ Về',
    'acdd': 'Anh Cứ Đi Đi',
    'naxd': 'Nắng Ấm Xa Dần',
    'cctvlc': 'Có Chàng Trai Viết Lên Cây',
    'bhdn': 'Bông Hoa Đẹp Nhất',
    'nhqed': 'Người Hãy Quên Em Đi',
    'cdts': 'Cô Đơn Trên Sofa',
    'ts': 'Tái Sinh',
    'klb': 'Khóa Ly Biệt',
    'mnccc': 'Mắt Nai Cha Cha Cha',
    'vdmtt': 'Về Đâu Mái Tóc Người Thương',
    'xtnn': 'Xin Trả Nợ Người',
  };

  String _stripVietnameseDiacritics(String input) {
    const src =
        'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
    const dst =
        'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';
    final lower = input.toLowerCase();
    final sb = StringBuffer();
    for (int i = 0; i < lower.length; i++) {
      final ch = lower[i];
      final idx = src.indexOf(ch);
      sb.write(idx >= 0 ? dst[idx] : ch);
    }
    return sb.toString();
  }

  String _extractVietnameseInitials(String title) {
    final cleaned = _stripVietnameseDiacritics(title)
        .replaceAll(
            RegExp(
                r'\b(karaoke|beat|official|mv|lyrics|lyric|tone|nam|nu|nhac|song|remix|vinahouse|hd|4k|1080p|cover)\b'),
            ' ')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ');
    final words =
        cleaned.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    return words.map((w) => w[0]).join();
  }

  List<String> _getInitialsSuggestions(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return const [];
    // Cho phép gõ liền ("cdxed") hoặc cách từng chữ cái ("c d x e d")
    final parts = trimmed.split(RegExp(r'\s+'));
    final bool isSpacedInitials =
        parts.length >= 2 && parts.every((p) => p.length == 1);
    if (trimmed.contains(' ') && !isSpacedInitials) return const [];
    final key = _stripVietnameseDiacritics(trimmed)
        .replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (key.length < 2) return const [];

    final matches = <String>[];
    final seenLower = <String>{};

    if (_vietnameseSongInitialsMap.containsKey(key)) {
      final exact = _vietnameseSongInitialsMap[key]!;
      if (seenLower.add(exact.toLowerCase())) matches.add(exact);
    }

    for (final entry in _vietnameseSongInitialsMap.entries) {
      if (entry.key != key && entry.key.startsWith(key)) {
        if (seenLower.add(entry.value.toLowerCase())) {
          matches.add(entry.value);
          if (matches.length >= 6) return matches;
        }
      }
    }

    final pool = <Video>[
      ..._searchResults,
      ..._cachedKaraokeSuggestions,
      ..._cachedMusicSuggestions,
    ];
    for (final v in pool) {
      final init = _extractVietnameseInitials(v.title);
      if (init.startsWith(key) || (key.length >= 3 && init.contains(key))) {
        final cleanTitle = v.title.split(RegExp(r'[\|\(\[]')).first.trim();
        if (cleanTitle.isNotEmpty && seenLower.add(cleanTitle.toLowerCase())) {
          matches.add(cleanTitle);
          if (matches.length >= 6) break;
        }
      }
    }
    return matches;
  }

  Future<String?> _resolveInitialsViaYouTubeSuggest(String key) async {
    if (key.length < 2 ||
        key.length > 10 ||
        !RegExp(r'^[a-z]+$').hasMatch(key)) {
      return null;
    }
    try {
      final uri = Uri.parse(
        'https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&hl=vi&gl=vn&q=${Uri.encodeQueryComponent("karaoke $key")}',
      );
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
      try {
        final req = await client.getUrl(uri).timeout(const Duration(seconds: 2));
        final resp = await req.close().timeout(const Duration(seconds: 2));
        if (resp.statusCode != 200) return null;
        final body = await resp.transform(utf8.decoder).join();
        final decoded = jsonDecode(body);
      if (decoded is! List || decoded.length < 2 || decoded[1] is! List) {
        return null;
      }
      final suggestions =
          (decoded[1] as List).map((e) => e.toString()).toList();
      for (final s in suggestions) {
        final cleaned = s
            .replaceAll(RegExp(r'\bkaraoke\b', caseSensitive: false), '')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (cleaned.isEmpty) continue;
        final words = _stripVietnameseDiacritics(cleaned)
            .toLowerCase()
            .split(RegExp(r'[^a-z0-9]+'))
            .where((w) => w.isNotEmpty)
            .toList();
        if (words.length >= key.length) {
          final prefixInitials = words.take(key.length).map((w) => w[0]).join();
          if (prefixInitials == key) return cleaned;
          final allInitials = words.map((w) => w[0]).join();
          if (allInitials.startsWith(key) || allInitials.contains(key)) {
            return cleaned;
          }
        }
      }
      if (suggestions.isNotEmpty) {
        final first = suggestions.first
            .replaceAll(RegExp(r'\bkaraoke\b', caseSensitive: false), '')
            .trim();
        if (first.isNotEmpty && first.toLowerCase() != key) return first;
      }
      } finally {
        client.close(force: true);
      }
    } catch (_) {}
    return null;
  }

  Future<void> _searchYouTube(String query,
      {bool keepCurrentTab = false, bool keepKeyboardOpen = false}) async {
    if (query.trim().isEmpty) {
      _loadSuggestedNewSongs(shuffleQueries: true);
      return;
    }

    if (!keepKeyboardOpen) {
      FocusManager.instance.primaryFocus?.unfocus();
    }

    setState(() {
      _isShowingSuggestions = false;
      if (!keepCurrentTab && !_isDirectSingingMode) {
        _currentIndex = 0;
      }
      if (_isDirectSingingMode) {
        _directSubTab = 0; // Hiển thị danh sách kết quả ngay trong Ca trực tiếp
      }
      _isSearching = true;
      _searchResults.clear();
      if (_searchController.text != query) {
        _searchController.text = query;
      }
    });

    final String rawTrimmed = query.trim();
    final String cleanSingleLetter =
        _stripVietnameseDiacritics(rawTrimmed).toLowerCase();
    final bool isSingleLetterPrefix =
        RegExp(r'^[a-z]$').hasMatch(cleanSingleLetter);

    String finalQuery = rawTrimmed;
    if (isSingleLetterPrefix) {
      // Khi nhập 1 chữ cái (vd: "T"), tìm các bài hát bắt đầu bằng chữ cái đó
      final prefixMatches = _vietnameseSongInitialsMap.values
          .where((title) => _stripVietnameseDiacritics(title)
              .toLowerCase()
              .startsWith(cleanSingleLetter))
          .toList();
      final ytLetterGuess =
          await _resolveInitialsViaYouTubeSuggest(cleanSingleLetter);
      if (prefixMatches.isNotEmpty) {
        finalQuery = prefixMatches.first;
      } else if (ytLetterGuess != null && ytLetterGuess.isNotEmpty) {
        finalQuery = ytLetterGuess;
      }
    } else if (!finalQuery.contains(' ') && finalQuery.length >= 2) {
      final initMatches = _getInitialsSuggestions(finalQuery);
      if (initMatches.isNotEmpty) {
        finalQuery = initMatches.first;
      } else {
        final cleanKey =
            _stripVietnameseDiacritics(finalQuery.trim()).toLowerCase();
        if (RegExp(r'^[a-z]{2,10}$').hasMatch(cleanKey)) {
          final ytGuess = await _resolveInitialsViaYouTubeSuggest(cleanKey);
          if (ytGuess != null && ytGuess.isNotEmpty) {
            finalQuery = ytGuess;
          }
        }
      }
    }
    final resTag = _activeResolutionSearchTag();
    final tagPart = resTag.isNotEmpty ? " $resTag" : "";
    if (finalQuery.toLowerCase() == "mới nhất") {
      finalQuery = _isKaraokeMode
          ? "karaoke mới nhất ${DateTime.now().year}$tagPart"
          : "nhạc trẻ mới nhất ${DateTime.now().year}$tagPart official mv";
    } else {
      finalQuery = finalQuery.toLowerCase().replaceAll("karaoke", "").trim();
      if (_isKaraokeMode) {
        finalQuery = "$finalQuery karaoke$tagPart";
      } else {
        finalQuery = "$finalQuery$tagPart -karaoke -beat";
      }
    }

    try {
      var valid = await _fastYouTubeSearch(finalQuery);
      if (valid.isEmpty && finalQuery != query.trim()) {
        valid = await _fastYouTubeSearch(query.trim());
      }
      if (!_isListening && _directController != null) {
        _directController!.setVolume(_isDirectMuted ? 0.0 : _directVolume);
      }

      if (mounted) {
        final filtered = _isKaraokeMode
            ? valid
                .where((v) => _isLikelyKaraokeTitle(v.title, v.author))
                .toList()
            : valid
                .where((v) => !_isLikelyKaraokeTitle(v.title, v.author))
                .toList();
        List<Video> finalList = (filtered.isNotEmpty ? filtered : valid).take(30).toList();
        if (isSingleLetterPrefix && finalList.length > 1) {
          bool startsWithLetter(Video v) {
            final cleanedTitle = _stripVietnameseDiacritics(v.title)
                .toLowerCase()
                .replaceAll(
                    RegExp(r'\b(karaoke|nhac song|beat|official|mv|tone nam|tone nu)\b'),
                    ' ')
                .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
                .trim();
            return cleanedTitle.startsWith(cleanSingleLetter);
          }

          final matching = finalList.where(startsWithLetter).toList();
          final others = finalList.where((v) => !startsWithLetter(v)).toList();
          finalList = [...matching, ...others];
        }
        setState(() {
          _searchResults = finalList;
          _isSearching = false;
        });

        if (_searchResults.isEmpty) {
          _showSnack("Không tìm thấy kết quả nào!", color: Colors.orange);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSearching = false);
        _showSnack("Lỗi tải dữ liệu YouTube, vui lòng thử lại!",
            color: Colors.redAccent);
      }
    }
  }

  Future<void> _playNowOnTv(Map<String, dynamic> song) async {
    setState(() => _isProcessing = true);
    final ok = await _sendCommandToTv({"action": "PLAY_NOW", "song": song});
    if (mounted) {
      setState(() {
        _isProcessing = false;
        if (ok) _tvIsPaused = false;
      });
      if (ok) {
        _showSnack("▶️ Đang phát trên Tivi: ${song['title']}",
            color: Colors.green);
      }
    }
  }

  Future<void> _addToTvQueue(Map<String, dynamic> song) async {
    final ok = await _sendCommandToTv({"action": "ADD", "song": song});
    if (ok && mounted) {
      _showSnack("✅ Đã thêm vào Tivi: ${song['title']}", color: Colors.blue);
    }
  }

  Future<void> _prioritizeOnTv(Map<String, dynamic> song) async {
    final ok = await _sendCommandToTv({"action": "PRIORITIZE", "song": song});
    if (ok && mounted) {
      _showSnack("⏫ Ưu tiên trên Tivi: ${song['title']}", color: Colors.amber);
    }
  }

  Future<void> _deleteFromTvQueue(Map<String, dynamic> song) async {
    final ok = await _sendCommandToTv({
      "action": "DELETE",
      "song": {"id": song['id'], "title": song['title']},
    });
    if (ok && mounted) {
      _showSnack("🗑️ Đã xóa khỏi Tivi: ${song['title']}");
    }
  }

  // ===========================================================================
  // PHẦN 2: ĐỘNG CƠ CA TRỰC TIẾP TRÊN ĐIỆN THOẠI & MÁY TÍNH BẢNG (1080P FULL HD)
  // ===========================================================================

  String get _directMarqueeText {
    String text = "      *** ";
    if (_directCurrentSong != null) {
      final badge =
          _directQualityBadge.isNotEmpty ? " [$_directQualityBadge]" : "";
      text += "▶ [ĐANG HÁT$badge] ${_directCurrentSong!['title']}      *** ";
      if (_directQueue.isNotEmpty) {
        text += "⏭ [BÀI TIẾP] ${_directQueue.first['title']}      *** ";
      } else {
        text += "🎤 HÃY CHỌN THÊM BÀI VÀO HÀNG CHỜ NHÉ! 🎤      *** ";
      }
    } else {
      text +=
          "PHÒNG KARAOKE DI ĐỘNG BAOKARA FULL HD 1080P      *** CHỌN BÀI ĐỂ CA TRỰC TIẾP TRÊN ĐIỆN THOẠI & MÁY TÍNH BẢNG      *** ";
    }
    return text;
  }

  Future<void> _initOrRefreshDirectIdleVideo() async {
    final old = _directIdleVideoController;
    _directIdleVideoController = null;
    if (old != null) {
      try {
        await old.dispose();
      } catch (_) {}
    }
    if (_directIdleMode == 'video_url' && _directIdlePath.startsWith('http')) {
      try {
        final ctrl = VideoPlayerController.networkUrl(
          Uri.parse(_directIdlePath),
          videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
        );
        await ctrl.initialize();
        await ctrl.setLooping(true);
        await ctrl.setVolume(0.0);
        if (_directController == null) {
          await ctrl.play();
        }
        if (!mounted) {
          await ctrl.dispose();
          return;
        }
        setState(() => _directIdleVideoController = ctrl);
      } catch (_) {}
      return;
    }
    if (_directIdleMode != 'video_file' ||
        _directIdlePath.isEmpty ||
        !File(_directIdlePath).existsSync()) {
      if (mounted) setState(() {});
      return;
    }
    try {
      final ctrl = VideoPlayerController.file(
        File(_directIdlePath),
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );
      await ctrl.initialize();
      await ctrl.setLooping(true);
      await ctrl.setVolume(0.0);
      if (_directController == null) {
        await ctrl.play();
      }
      if (!mounted) {
        await ctrl.dispose();
        return;
      }
      setState(() => _directIdleVideoController = ctrl);
    } catch (_) {}
  }

  Future<void> _saveDirectIdleScreen(String mode, String path,
      {int? presetIndex}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('direct_idle_mode', mode);
    await prefs.setString('direct_idle_path', path);
    if (presetIndex != null) {
      await prefs.setInt('direct_idle_preset_idx', presetIndex);
    }
    if (!mounted) return;
    setState(() {
      _directIdleMode = mode;
      _directIdlePath = path;
      if (presetIndex != null) {
        _directIdlePresetIndex =
            presetIndex.clamp(0, _tvWallpaperPresetNames.length - 1);
      }
    });
    await _initOrRefreshDirectIdleVideo();
  }

  Future<void> _pickDirectIdleMedia() async {
    try {
      final res = await platform.invokeMethod('pickDirectIdleMedia');
      if (res is! Map) return;
      final type = res['type']?.toString() ?? '';
      final path = res['path']?.toString() ?? '';
      if (path.isEmpty) return;
      final mode = type == 'video' ? 'video_file' : 'image_file';
      await _saveDirectIdleScreen(mode, path);
      _showSnack(
        mode == 'video_file'
            ? "✅ Đã cài Video màn hình chờ!"
            : "✅ Đã cài Ảnh màn hình chờ!",
        color: Colors.green,
      );
    } catch (_) {
      _showSnack("❌ Không chọn được ảnh/video từ máy!", color: Colors.redAccent);
    }
  }

  Future<void> _showDirectIdleUrlDialog() async {
    final ctrl = TextEditingController(
      text: _directIdleMode == 'image_url' ? _directIdlePath : '',
    );
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1C2C),
        title: const Text(
          "Link Ảnh Màn Hình Chờ",
          style: TextStyle(color: Colors.amberAccent, fontSize: 16),
        ),
        content: TextField(
          controller: ctrl,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: "Dán link ảnh (https://...)",
            hintStyle: TextStyle(color: Colors.white38),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Hủy", style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            onPressed: () async {
              final url = ctrl.text.trim();
              Navigator.pop(ctx);
              if (url.isNotEmpty) {
                await _saveDirectIdleScreen('image_url', url);
                _showSnack("✅ Đã cài ảnh nền từ Link!", color: Colors.green);
              }
            },
            child: const Text("Lưu"),
          ),
        ],
      ),
    );
  }

  Widget _buildDirectIdleStageWidget() {
    Widget? mediaBg;
    if ((_directIdleMode == 'video_file' || _directIdleMode == 'video_url') &&
        _directIdleVideoController != null &&
        _directIdleVideoController!.value.isInitialized) {
      final sz = _directIdleVideoController!.value.size;
      mediaBg = SizedBox.expand(
        child: FittedBox(
          fit: BoxFit.cover,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: sz.width > 0 ? sz.width : 1280,
            height: sz.height > 0 ? sz.height : 720,
            child: VideoPlayer(_directIdleVideoController!),
          ),
        ),
      );
    } else if (_directIdleMode == 'image_file' &&
        _directIdlePath.isNotEmpty &&
        File(_directIdlePath).existsSync()) {
      mediaBg = Image.file(
        File(_directIdlePath),
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
      );
    } else if (_directIdleMode == 'image_url' && _directIdlePath.isNotEmpty) {
      mediaBg = Image.network(
        _directIdlePath,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
      );
    } else if (_directIdleMode == 'preset') {
      final idx =
          _directIdlePresetIndex.clamp(0, _tvWallpaperPresetNames.length - 1);
      const assetMap = {
        1: 'assets/wallpapers/mic_notes_1.jpg',
        2: 'assets/wallpapers/mic_notes_2.jpg',
        3: 'assets/wallpapers/music_ring.jpg',
        4: 'assets/wallpapers/sound_wave.jpg',
      };
      if (assetMap.containsKey(idx)) {
        mediaBg = Image.asset(
          assetMap[idx]!,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        );
      } else if (idx == 0) {
        mediaBg = Image.network(
          'https://images.unsplash.com/photo-1514525253161-7a46d19cd819?auto=format&fit=crop&w=1920&q=80',
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        );
      } else if (idx == 6 || idx == 7) {
        final bool isBaokara = idx == 6;
        mediaBg = Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isBaokara
                  ? const [Color(0xFF1A0536), Color(0xFF0A1B4D), Color(0xFF31072C)]
                  : const [Color(0xFF061B3A), Color(0xFF1C0938), Color(0xFF04222A)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Center(
            child: Text(
              isBaokara ? "BAOKARA" : "KARAOKE online",
              style: TextStyle(
                color: Colors.white,
                fontSize: isBaokara ? 34 : 26,
                fontWeight: FontWeight.w900,
                letterSpacing: 2.2,
                shadows: [
                  Shadow(
                    color: isBaokara ? Colors.pinkAccent : Colors.cyanAccent,
                    blurRadius: 18,
                  ),
                ],
              ),
            ),
          ),
        );
      }
    }

    if (mediaBg != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          mediaBg,
          if (_searchResults.isNotEmpty)
            Positioned(
              bottom: 12,
              left: 0,
              right: 0,
              child: Center(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.pinkAccent.withOpacity(0.9),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                  onPressed: () {
                    final v = _searchResults.first;
                    _playDirectNow({
                      'id': v.id.value,
                      'title': v.title,
                      'thumb': v.thumbnails.highResUrl,
                    });
                  },
                  icon: const Icon(Icons.play_arrow),
                  label: const Text("Hát ngay bài đầu tiên"),
                ),
              ),
            ),
        ],
      );
    }

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF2A0845), Color(0xFF0F051D)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.mic_external_on, color: Colors.pinkAccent, size: 48),
          const SizedBox(height: 10),
          const Text(
            "SÂN KHẤU CA TRỰC TIẾP FULL HD",
            style: TextStyle(
              color: Colors.amberAccent,
              fontWeight: FontWeight.bold,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            "Bấm nút ▶ ở danh sách bên dưới để bắt đầu hát ngay!",
            style: TextStyle(color: Colors.white70, fontSize: 12),
            textAlign: TextAlign.center,
          ),
          if (_searchResults.isNotEmpty) ...[
            const SizedBox(height: 12),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.pinkAccent,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              onPressed: () {
                final v = _searchResults.first;
                _playDirectNow({
                  'id': v.id.value,
                  'title': v.title,
                  'thumb': v.thumbnails.highResUrl,
                });
              },
              icon: const Icon(Icons.play_arrow),
              label: const Text("Hát ngay bài đầu tiên"),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _disposeDirectController() async {
    final old = _directController;
    if (old == null) return;
    _directController = null;
    if (mounted) setState(() {});
    try {
      await old.pause();
    } catch (_) {}
    try {
      await old.dispose();
    } catch (_) {}
  }

  Map<String, dynamic> _normalizeDirectSong(Map<String, dynamic> raw) {
    final copy = Map<String, dynamic>.from(raw);
    final id = copy['id']?.toString() ?? '';
    copy['thumb'] = YoutubeStreamService.sharpenThumbnailUrl(
      copy['thumb']?.toString(),
      videoId: id,
    );
    return copy;
  }

  void _syncActionToTvIfConnected(Map<String, dynamic> payload) {
    if (_isConnected ||
        (_ws != null && _ws!.readyState == WebSocket.open) ||
        _currentIp.isNotEmpty) {
      unawaited(_sendCommandToTv(payload, showMenuIfDisconnected: false));
    }
  }

  void _toggleDirectMute() {
    setState(() => _isDirectMuted = !_isDirectMuted);
    _directController?.setVolume(_isDirectMuted ? 0.0 : _directVolume);
    _showSnack(
      _isDirectMuted
          ? "🔇 Đã tắt tiếng trên máy (vẫn phát hình & âm thanh trên Tivi)"
          : "🔊 Đã bật tiếng trên máy",
      color: _isDirectMuted ? Colors.orange : Colors.green,
    );
  }
  void _prewarmDirectSong(String? videoId) {
    if (videoId == null || videoId.isEmpty) return;
    _directStreamService.resolveStream(
      videoId,
      maxResolution: _directMaxResolution,
    );
  }

  Future<bool> _tryInitDirectSource(
    PreparedPlaybackSource prepared,
    int reqId, {
    ResolvedYoutubeStream? resolvedForFallback,
    Duration? initialSeekPosition,
  }) async {
    await _disposeDirectController();
    if (!mounted || reqId != _directPlayReqId) return false;

    final controller = VideoPlayerController.networkUrl(
      prepared.uri,
      formatHint: prepared.formatHint,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );

    try {
      await controller.initialize().timeout(const Duration(seconds: 20));
      if (!mounted || reqId != _directPlayReqId) {
        await controller.dispose();
        return false;
      }

      if (initialSeekPosition != null &&
          initialSeekPosition > const Duration(seconds: 2) &&
          controller.value.duration >
              initialSeekPosition + const Duration(seconds: 5)) {
        try {
          await controller.seekTo(initialSeekPosition);
        } catch (_) {}
      }

      bool completedOnce = false;
      bool erroredOnce = false;

      controller.addListener(() {
        if (!mounted ||
            reqId != _directPlayReqId ||
            _directController != controller) {
          return;
        }
        final val = controller.value;
        if (val.hasError && !erroredOnce) {
          erroredOnce = true;
          if (prepared.mode == 'dash' &&
              resolvedForFallback != null &&
              resolvedForFallback.hasHls) {
            _recoverDirectWithHls(resolvedForFallback, reqId);
          } else {
            setState(() {
              _isDirectLoading = false;
              _directErrorMsg =
                  "Không giải mã được video này. Bấm [Qua bài] để hát bài tiếp!";
            });
          }
          return;
        }

        if (val.isInitialized &&
            !val.hasError &&
            val.isCompleted &&
            val.duration > const Duration(seconds: 2) &&
            !completedOnce) {
          completedOnce = true;
          _playNextDirect(fromAutoComplete: true);
        }
      });

      await controller.setVolume(_isDirectMuted ? 0.0 : _directVolume);
      await controller.play();
      _enforceKeepScreenOn();

      if (!mounted || reqId != _directPlayReqId) {
        await controller.dispose();
        return false;
      }

      setState(() {
        _directController = controller;
        _directQualityBadge = prepared.qualityLabel;
        _isDirectLoading = false;
        _directErrorMsg = null;
      });
      _scheduleHideFullscreenHud();
      _revealDirectStageHud();

      // Đồng bộ chính xác vị trí phát sang TV để không bị trễ nhịp
      final syncSongId = _directCurrentSong?['id']?.toString() ?? '';
      if (_isConnected && syncSongId.isNotEmpty) {
        void pushPos() {
          if (!mounted ||
              reqId != _directPlayReqId ||
              _directController != controller ||
              !controller.value.isInitialized) return;
          _syncActionToTvIfConnected({
            'action': 'SYNC_DIRECT_POS',
            'videoId': syncSongId,
            'positionMs': controller.value.position.inMilliseconds,
          });
        }

        pushPos();
        for (final delayMs in [1200, 2600, 4500]) {
          Future.delayed(Duration(milliseconds: delayMs), pushPos);
        }
      }
      return true;
    } catch (e) {
      try {
        await controller.dispose();
      } catch (_) {}
      return false;
    }
  }

  Future<void> _recoverDirectWithHls(
    ResolvedYoutubeStream resolved,
    int reqId,
  ) async {
    if (!mounted || reqId != _directPlayReqId) return;
    setState(() => _isDirectLoading = true);
    final hls = await _directStreamService.preparePlaybackSource(
      resolved,
      maxResolution: _directMaxResolution,
      preferHls: true,
    );
    if (hls != null) {
      final ok = await _tryInitDirectSource(hls, reqId);
      if (ok) return;
    }
    if (mounted && reqId == _directPlayReqId) {
      setState(() {
        _isDirectLoading = false;
        _directErrorMsg =
            "Không thể phát luồng video này. Bấm [Qua bài] để tiếp tục!";
      });
    }
  }

  Future<void> _playDirectNow(
    Map<String, dynamic> rawSong, {
    bool jumpToTab = true,
    bool syncToTv = true,
    bool preserveVocalBackup = false,
    Duration? initialSeekPosition,
  }) async {
    final int reqId = ++_directPlayReqId;
    final song = _normalizeDirectSong(rawSong);
    final videoId = song['id']?.toString() ?? '';

    if (!preserveVocalBackup) {
      _directVocalSourceSong = null;
    }

    // Đồng bộ phát ngay trên Tivi Baokara cùng thời điểm nếu đang nối Tivi
    _enforceKeepScreenOn();
    _recordDirectHistory(song);
    if (syncToTv) {
      _tvIsPaused = false;
      _syncActionToTvIfConnected({"action": "PLAY_NOW", "song": song});
    }

    setState(() {
      _directQueue.removeWhere((s) => s['id'] == videoId);
      _directCurrentSong = song;
      _directQualityBadge = "";
      _isDirectLoading = true;
      _directErrorMsg = null;
      if (jumpToTab) {
        _showModeSelector = false;
        _isDirectSingingMode = true;
      }
    });

    if (_isConnected && syncToTv) {
      _showSnack("🎤📺 Đang phát đồng bộ Máy & Tivi: ${song['title']}",
          color: Colors.green);
    }

    await _disposeDirectController();
    if (!mounted || reqId != _directPlayReqId) return;

    bool played = false;
    for (int pass = 0; pass < 2 && !played; pass++) {
      final resolved = await _directStreamService.resolveStream(
        videoId,
        maxResolution: _directMaxResolution,
        forceRefresh: pass > 0,
      );
      if (!mounted || reqId != _directPlayReqId) return;

      if (resolved != null) {
        final primary = await _directStreamService.preparePlaybackSource(
          resolved,
          maxResolution: _directMaxResolution,
          preferHls: false,
        );
        if (primary != null) {
          played = await _tryInitDirectSource(
            primary,
            reqId,
            resolvedForFallback: resolved,
            initialSeekPosition: initialSeekPosition,
          );
        }
        if (!played &&
            mounted &&
            reqId == _directPlayReqId &&
            primary?.mode == 'dash' &&
            resolved.hasHls) {
          final hlsFallback = await _directStreamService.preparePlaybackSource(
            resolved,
            maxResolution: _directMaxResolution,
            preferHls: true,
          );
          if (hlsFallback != null) {
            played = await _tryInitDirectSource(
              hlsFallback,
              reqId,
              initialSeekPosition: initialSeekPosition,
            );
          }
        }
      }
    }

    if (!mounted || reqId != _directPlayReqId) return;
    if (played) {
      if (_directQueue.isNotEmpty) {
        _prewarmDirectSong(_directQueue.first['id']?.toString());
      }
    } else {
      setState(() {
        _isDirectLoading = false;
        _directErrorMsg =
            "Bài hát này bị hạn chế hoặc lỗi mạng. Vui lòng chọn bài khác!";
      });
    }
  }

  void _addToDirectQueue(Map<String, dynamic> rawSong,
      {bool prioritize = false}) {
    final song = _normalizeDirectSong(rawSong);
    final id = song['id']?.toString() ?? '';

    if (_directCurrentSong == null && !_isDirectLoading) {
      _playDirectNow(song, jumpToTab: true, syncToTv: true);
      if (!_isConnected) {
        _showSnack("🎤 Bắt đầu ca trực tiếp: ${song['title']}",
            color: Colors.pinkAccent);
      }
      return;
    }

    setState(() {
      final existingIdx = _directQueue.indexWhere((s) => s['id'] == id);
      if (existingIdx != -1) {
        final item = _directQueue.removeAt(existingIdx);
        if (prioritize) {
          _directQueue.insert(0, item);
        } else {
          _directQueue.add(item);
        }
      } else {
        if (prioritize) {
          _directQueue.insert(0, song);
        } else {
          _directQueue.add(song);
        }
      }
    });
    _prewarmDirectSong(id);
    // Đồng bộ thêm/ưu tiên vào hàng đợi Tivi Baokara
    _syncActionToTvIfConnected({
      "action": prioritize ? "PRIORITIZE" : "ADD",
      "song": song,
    });
    _showSnack(
      prioritize
          ? (_isConnected
              ? "⏫ Đã ưu tiên trên Máy & Tivi: ${song['title']}"
              : "⏫ Đã ưu tiên Ca trực tiếp: ${song['title']}")
          : (_isConnected
              ? "🎤📺 Đã thêm vào Máy & Tivi: ${song['title']}"
              : "🎤 Đã thêm vào Ca trực tiếp: ${song['title']}"),
      color: prioritize ? Colors.amber : Colors.pinkAccent,
    );
  }

  Future<void> _playNextDirect({bool fromAutoComplete = false}) async {
    if (_directQueue.isNotEmpty) {
      final next = _directQueue.removeAt(0);
      // Nếu tự hết bài mà Tivi vừa tự chuyển sang đúng bài này trước nửa giây thì không gửi lại PLAY_NOW để tránh tua lại đầu bài trên Tivi
      final bool tvAlreadyPlayingNext = fromAutoComplete &&
          _currentSong != null &&
          _currentSong!['id']?.toString() == next['id']?.toString();
      await _playDirectNow(
        next,
        jumpToTab: false,
        syncToTv: !tvAlreadyPlayingNext,
      );
    } else {
      if (!fromAutoComplete) {
        _syncActionToTvIfConnected({"action": "NEXT"});
      }
      ++_directPlayReqId;
      await _disposeDirectController();
      if (!mounted) return;
      setState(() {
        _directCurrentSong = null;
        _directQualityBadge = "";
        _isDirectLoading = false;
        _directErrorMsg = null;
      });
      _showSnack("🎤 Đã hết bài trong hàng chờ Ca trực tiếp!",
          color: Colors.purple);
    }
  }

  Future<void> _stopDirectPlayer() async {
    ++_directPlayReqId;
    if (_isDirectFullscreen) {
      await _exitDirectFullscreen();
    }
    await _disposeDirectController();
    if (!mounted) return;
    setState(() {
      _directCurrentSong = null;
      _directQualityBadge = "";
      _isDirectLoading = false;
      _directErrorMsg = null;
    });
  }

  Timer? _seekSyncDebounce;

  void _syncCurrentDirectStateToTv() {
    if (!_isConnected || _directCurrentSong == null) return;
    final ctrl = _directController;
    final int posMs = (ctrl != null && ctrl.value.isInitialized)
        ? ctrl.value.position.inMilliseconds
        : 0;
    final bool isPlaying = (ctrl != null && ctrl.value.isInitialized)
        ? ctrl.value.isPlaying
        : false;
    _sendCommandToTv({
      "action": "PLAY_NOW",
      "song": _directCurrentSong,
      "positionMs": posMs,
    }, showMenuIfDisconnected: false);
    if (ctrl != null && ctrl.value.isInitialized && !isPlaying) {
      Future.delayed(const Duration(milliseconds: 500), () {
        if (!mounted || !_isConnected) return;
        _sendCommandToTv({
          "action": "SET_PLAYING",
          "playing": false,
          "positionMs": posMs,
        }, showMenuIfDisconnected: false);
      });
    }
  }

  void _seekDirectAndSyncTv(int targetMs, {bool syncImmediate = false}) {
    final ctrl = _directController;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    final maxMs = ctrl.value.duration.inMilliseconds;
    final clampedMs = targetMs.clamp(0, maxMs > 0 ? maxMs : targetMs);
    ctrl.seekTo(Duration(milliseconds: clampedMs));
    _seekSyncDebounce?.cancel();
    if (syncImmediate) {
      _syncActionToTvIfConnected({
        "action": "SEEK_TO",
        "positionMs": clampedMs,
      });
    } else {
      _seekSyncDebounce = Timer(const Duration(milliseconds: 180), () {
        if (!mounted) return;
        _syncActionToTvIfConnected({
          "action": "SEEK_TO",
          "positionMs": clampedMs,
        });
      });
    }
  }

  Future<void> _replayDirectFromStart() async {
    final ctrl = _directController;
    if (ctrl != null && ctrl.value.isInitialized) {
      await ctrl.seekTo(Duration.zero);
      await ctrl.play();
      _tvIsPaused = false;
      setState(() {});
    }
    _syncActionToTvIfConnected({"action": "REPLAY"});
  }

  bool get _isUnifiedPlaying {
    final ctrl = _directController;
    if (ctrl != null && ctrl.value.isInitialized) {
      return ctrl.value.isPlaying;
    }
    if (_currentSong != null) {
      return !_tvIsPaused;
    }
    return false;
  }

  /// Nút Dừng / Phát đồng bộ chung cho cả tab Bài hát, Ca trực tiếp, Mini-Player và Toàn màn hình
  void _handleUnifiedPlayPause() {
    FocusManager.instance.primaryFocus?.unfocus();
    final ctrl = _directController;
    if (ctrl != null && ctrl.value.isInitialized) {
      bool shouldPlay = false;
      if (ctrl.value.isPlaying) {
        ctrl.pause();
        _tvIsPaused = true;
        shouldPlay = false;
      } else {
        ctrl.play();
        _tvIsPaused = false;
        shouldPlay = true;
        _enforceKeepScreenOn();
      }
      _syncActionToTvIfConnected({
        "action": "SET_PLAYING",
        "playing": shouldPlay,
        "positionMs": ctrl.value.position.inMilliseconds,
      });
      setState(() {});
      _scheduleHideFullscreenHud();
      _revealDirectStageHud();
      return;
    }

    setState(() => _tvIsPaused = !_tvIsPaused);
    _sendCommandToTv({"action": "PAUSE_RESUME"});
  }

  /// Nút Phát lại đồng bộ chung
  void _handleUnifiedReplay() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_directCurrentSong != null) {
      _replayDirectFromStart();
    } else {
      setState(() => _tvIsPaused = false);
      _sendCommandToTv({"action": "REPLAY"});
    }
  }

  /// Nút Qua bài đồng bộ chung cho cả tab Bài hát và tab Ca trực tiếp
  void _handleUnifiedNext() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_directQueue.isNotEmpty || _directCurrentSong != null) {
      _playNextDirect();
    } else {
      setState(() => _tvIsPaused = false);
      _sendCommandToTv({"action": "NEXT"});
    }
  }

  /// Nút Âm lượng (- / +) hoạt động trực tiếp trên loa Điện thoại/Máy tính bảng ở tab Ca trực tiếp và đồng bộ Tivi
  Future<void> _handleUnifiedVolume(int delta) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final bool isDirectContext = _isDirectSingingMode ||
        _directController != null ||
        _directCurrentSong != null;

    if (isDirectContext) {
      // Nếu đang tắt loa máy (_isDirectMuted) thì giữ nguyên trạng thái tắt loa kể cả khi bấm tăng âm lượng
      if (!_isDirectMuted) {
        _directVolume = 1.0;
        _directController?.setVolume(1.0);
        try {
          await platform.invokeMethod<int>('adjustDeviceVolume', {
            'delta': delta,
            'showUi': true,
          });
        } catch (_) {
          setState(() {
            _directVolume = (_directVolume + delta * 0.1).clamp(0.0, 1.0);
          });
          _directController?.setVolume(_directVolume);
        }
      }
      // Đồng thời gửi lệnh âm lượng sang Tivi nếu đang kết nối (không bật menu nối Tivi làm phiền khi hát trên máy)
      if (_isConnected) {
        _syncActionToTvIfConnected(
            {"action": delta > 0 ? "VOL_UP" : "VOL_DOWN"});
      }
    } else {
      await _sendCommandToTv(
        {"action": delta > 0 ? "VOL_UP" : "VOL_DOWN"},
        showMenuIfDisconnected: true,
      );
    }
    _scheduleHideFullscreenHud();
  }

  Future<void> _enterDirectFullscreen() async {
    FocusManager.instance.primaryFocus?.unfocus();
    _enforceKeepScreenOn();
    setState(() {
      _isDirectFullscreen = true;
      _showFullscreenControls = true;
    });
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _scheduleHideFullscreenHud();
  }

  Future<void> _exitDirectFullscreen() async {
    _directStageHudTimer?.cancel();
    _fullscreenHudTimer?.cancel();
    _enforceKeepScreenOn();
    setState(() {
      _isDirectFullscreen = false;
      _showFullscreenControls = true;
    });
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _applyOrientationForCurrentMode();
  }

  void _scheduleHideFullscreenHud() {
    _directStageHudTimer?.cancel();
    _fullscreenHudTimer?.cancel();
    if (!_isDirectFullscreen) return;
    _fullscreenHudTimer = Timer(const Duration(seconds: 4), () {
      if (mounted &&
          _isDirectFullscreen &&
          _directController?.value.isPlaying == true) {
        setState(() => _showFullscreenControls = false);
      }
    });
  }

  static String _formatDuration(Duration d) {
    final totalSec = d.inSeconds < 0 ? 0 : d.inSeconds;
    final min = (totalSec ~/ 60).toString().padLeft(2, '0');
    final sec = (totalSec % 60).toString().padLeft(2, '0');
    return '$min:$sec';
  }

  // ===========================================================================
  // PHẦN 3: GIAO DIỆN CHÍNH (ĐIỆN THOẠI, MÁY TÍNH BẢNG & TOÀN MÀN HÌNH)
  // ===========================================================================

  static bool _isLikelyKaraokeTitle(String title, [String author = '']) {
    final combined = '${title.toLowerCase()} | ${author.toLowerCase()}';
    const markers = [
      'karaoke',
      'beat',
      'tone nam',
      'tone nữ',
      'tone nu',
      'tông nam',
      'tông nữ',
      'instrumental',
      'nhạc nền',
      'tách lời',
    ];
    for (final m in markers) {
      if (combined.contains(m)) return true;
    }
    return false;
  }

  static String _cleanSongTitleForVocalSwitch(String rawTitle) {
    var s = rawTitle;
    s = s.replaceAll(RegExp(r'\[.*?\]|\(.*?\)'), ' ');
    s = s.replaceAll(
      RegExp(
        r'\b(karaoke|beat|instrumental|official|mv|video|lyric|lyrics|hd|4k|1080p|tone\s*nam|tone\s*nữ|tone\s*nu|nhạc\s*sống|phối\s*mới|tách\s*lời)\b',
        caseSensitive: false,
      ),
      ' ',
    );
    s = s.replaceAll(RegExp(r'[|\-–—_]+'), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.isNotEmpty ? s : rawTitle.trim();
  }

  Future<void> _toggleUnifiedVocalOff() async {
    final bool isDirectContext = _isDirectSingingMode || _directCurrentSong != null;
    if (isDirectContext && _directCurrentSong != null) {
      await _setDirectVocalOff(!_isDirectVocalOff);
      if (_isConnected) {
        _sendCommandToTv({"action": "SET_VOCAL_OFF", "vocalOff": _isDirectVocalOff},
            showMenuIfDisconnected: false);
      }
    } else if (isDirectContext && _directCurrentSong == null) {
      _showSnack("⚠️ Chưa có bài hát đang phát để tắt lời",
          color: Colors.orange);
    } else {
      if (_currentSong == null) {
        _showSnack("⚠️ TV chưa có bài hát đang phát để tắt lời",
            color: Colors.orange);
        return;
      }
      final nextVal = !_tvVocalOff;
      setState(() => _tvVocalOff = nextVal);
      await _sendCommandToTv({"action": "SET_VOCAL_OFF", "vocalOff": nextVal});
      _showSnack(
        nextVal
            ? "🎤 Đang tắt lời bài đang phát trên TV..."
            : "🎵 Đang bật lại lời bài đang phát trên TV...",
        color: nextVal ? Colors.cyan : Colors.amber,
      );
    }
  }

  Future<void> _setDirectVocalOff(bool wantVocalOff) async {
    if (_isSwitchingDirectVocal) return;
    _isSwitchingDirectVocal = true;
    try {
      setState(() => _isDirectVocalOff = wantVocalOff);
      if (_directCurrentSong == null) {
        _showSnack(
          wantVocalOff
              ? "🎤 Đã BẬT Tắt lời hát trên máy"
              : "🎵 Đã TẮT chế độ Tắt lời hát",
          color: wantVocalOff ? Colors.cyan : Colors.amber,
        );
        return;
      }

      final cur = Map<String, dynamic>.from(_directCurrentSong!);
      final curId = cur['id']?.toString() ?? '';
      final curTitle = cur['title']?.toString() ?? '';
      final Duration curPos = _directController?.value.position ?? Duration.zero;
      final bool isCurKara = _isLikelyKaraokeTitle(curTitle);

      if (wantVocalOff) {
        if (isCurKara) {
          _showSnack("🎤 Bài này đang là bản Beat/Karaoke không lời",
              color: Colors.green);
          return;
        }
        _directVocalSourceSong = cur;
        _showSnack("🎤 Đang tắt lời bài đang phát...", color: Colors.cyan);
        final clean = _cleanSongTitleForVocalSwitch(curTitle);
        final results = await _yt.search.search('$clean karaoke beat');
        Video? pick;
        for (final v in results) {
          if (v.id.value != curId &&
              (v.duration == null || v.duration!.inSeconds > 30) &&
              _isLikelyKaraokeTitle(v.title, v.author)) {
            pick = v;
            break;
          }
        }
        pick ??= results.isNotEmpty ? results.first : null;
        if (pick != null && pick.id.value.isNotEmpty) {
          await _playDirectNow(
            {
              'id': pick.id.value,
              'title': pick.title,
              'thumb': pick.thumbnails.highResUrl,
            },
            jumpToTab: false,
            syncToTv: false,
            preserveVocalBackup: true,
            initialSeekPosition: curPos,
          );
        } else {
          _showSnack("⚠️ Không tìm thấy bản Beat cho bài này",
              color: Colors.orange);
        }
      } else {
        if (_directVocalSourceSong != null &&
            _directVocalSourceSong!['id']?.toString() != curId) {
          final orig = Map<String, dynamic>.from(_directVocalSourceSong!);
          _directVocalSourceSong = null;
          _showSnack("🎵 Đang bật lại lời bài đang phát...",
              color: Colors.amber);
          await _playDirectNow(
            orig,
            jumpToTab: false,
            syncToTv: false,
            preserveVocalBackup: false,
            initialSeekPosition: curPos,
          );
          return;
        }
        if (!isCurKara) {
          _showSnack("🎵 Đang phát bản có lời ca sĩ", color: Colors.amber);
          return;
        }
        _showSnack("🎵 Đang bật lại lời bài đang phát...", color: Colors.amber);
        final clean = _cleanSongTitleForVocalSwitch(curTitle);
        final results = await _yt.search.search('$clean official mv -karaoke');
        Video? pick;
        for (final v in results) {
          if (v.id.value != curId &&
              (v.duration == null || v.duration!.inSeconds > 30) &&
              !_isLikelyKaraokeTitle(v.title, v.author)) {
            pick = v;
            break;
          }
        }
        if (pick != null && pick.id.value.isNotEmpty) {
          await _playDirectNow(
            {
              'id': pick.id.value,
              'title': pick.title,
              'thumb': pick.thumbnails.highResUrl,
            },
            jumpToTab: false,
            syncToTv: false,
            preserveVocalBackup: false,
            initialSeekPosition: curPos,
          );
        } else {
          _showSnack("⚠️ Không tìm thấy bản có lời ca sĩ",
              color: Colors.orange);
        }
      }
    } catch (_) {
    } finally {
      _isSwitchingDirectVocal = false;
    }
  }

  void _pushTvSettingsUpdate(Map<String, dynamic> patch) {
    if (!_isConnected) {
      _showSnack("❌ Chưa nối Tivi để gửi cài đặt!", color: Colors.orange);
      return;
    }
    _sendCommandToTv({
      'action': 'UPDATE_TV_SETTINGS',
      'settings': patch,
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_showDirectSettingsOverlay) {
      return PopScope(
        canPop: false,
        onPopInvoked: (didPop) {
          if (didPop) return;
          setState(() => _showDirectSettingsOverlay = false);
        },
        child: Scaffold(
          appBar: AppBar(
            backgroundColor: const Color(0xFF141628),
            leading: IconButton(
              icon: const Icon(Icons.arrow_back_ios_new_rounded,
                  color: Colors.amberAccent),
              onPressed: () =>
                  setState(() => _showDirectSettingsOverlay = false),
            ),
            title: const Text(
              "Cài đặt Baokara",
              style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold),
            ),
          ),
          body: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: (_remoteThemes[_remoteThemeIndex]['phoneBg']
                    as List<Color>),
              ),
            ),
            child: _buildTvSettingsTab(),
          ),
        ),
      );
    }
    return PopScope(
      canPop: !_isDirectFullscreen && (_showModeSelector || !kIsAllInOneFlavor),
      onPopInvoked: (didPop) {
        if (didPop) return;
        if (_isDirectFullscreen) {
          _exitDirectFullscreen();
        } else if (kIsAllInOneFlavor && !_showModeSelector) {
          setState(() => _showModeSelector = true);
          _applyOrientationForCurrentMode();
        }
      },
      child: _isDirectFullscreen
          ? _buildDirectFullscreenScaffold()
          : (_showModeSelector
              ? _buildStartupModeSelectorScaffold()
              : (_isDirectSingingMode && _isDirectTabletMode
                  ? _buildDirectTabletKtvScaffold()
                  : Scaffold(
                  body: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: (_remoteThemes[_remoteThemeIndex]['phoneBg']
                            as List<Color>),
                      ),
                    ),
                    child: SafeArea(
                    child: GestureDetector(
                      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                      child: Column(
                        children: [
                          _buildTopControlBar(),
                          if (_isDirectSingingMode || _currentIndex != 3)
                            _buildFancySearchBar(),
                          if (!_isDirectSingingMode && _currentIndex == 0)
                            _buildCategoryChips(),
                          Expanded(
                            child: _isDirectSingingMode
                                ? _buildDirectKaraokeTab()
                                : (_currentIndex == 3
                                    ? _buildTvSettingsTab()
                                    : _buildMainContent()),
                          ),
                          if (!_isDirectSingingMode &&
                              _currentIndex != 3 &&
                              (_directCurrentSong != null || _isDirectLoading))
                            _buildDirectMiniPlayerBar(),
                        ],
                      ),
                    ),
                  ),
                  ),
                  bottomNavigationBar:
                      _isDirectSingingMode ? null : _buildBottomNav(),
                ))),
    );
  }

  Widget _buildStartupModeSelectorScaffold() {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final bool isWide = constraints.maxWidth >= 680;
            return Container(
              width: double.infinity,
              height: double.infinity,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: (_remoteThemes[_remoteThemeIndex]['phoneBg']
                      as List<Color>),
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: isWide ? 36 : 20,
                  vertical: isWide ? 20 : 18,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              _buildDynamicAppLogo(size: 44, radius: 12),
                              const SizedBox(width: 10),
                              const Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      "BAOKARA REMOTE",
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 18,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 0.6,
                                      ),
                                    ),
                                    Text(
                                      "Chọn chế độ sử dụng của bạn",
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          color: Colors.white60, fontSize: 11.5),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: _showConnectionMenu,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: _isConnected
                                  ? Colors.green.withOpacity(0.22)
                                  : Colors.white10,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: _isConnected
                                    ? Colors.greenAccent
                                    : Colors.white24,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.router,
                                  color: _isConnected
                                      ? Colors.greenAccent
                                      : Colors.amberAccent,
                                  size: 16,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  _isConnected ? "Đã nối Tivi" : "Nối Tivi",
                                  style: TextStyle(
                                    color: _isConnected
                                        ? Colors.greenAccent
                                        : Colors.amberAccent,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: isWide ? 24 : 26),

                    if (isWide)
                      Row(
                        children: [
                          Expanded(
                            child: _buildModeChoiceCard(
                              title: "CHỌN BÀI CHO TV",
                              subtitle:
                                  "Tìm bài hát, chọn kênh, điều khiển phát nhạc & xếp hàng chờ trên màn hình Tivi",
                              icon: Icons.tv_rounded,
                              colors: const [
                                Color(0xFF4A148C),
                                Color(0xFF1A237E),
                              ],
                              accent: Colors.amberAccent,
                              badge: _isConnected
                                  ? "TV Đã kết nối"
                                  : "Điều khiển Tivi",
                              onTap: () => setState(() {
                                _showModeSelector = false;
                                _isDirectSingingMode = false;
                                _currentIndex = 0;
                              }),
                            ),
                          ),
                          const SizedBox(width: 18),
                          Expanded(
                            child: _buildModeChoiceCard(
                              title: "CA TRỰC TIẾP TRÊN ĐIỆN THOẠI",
                              subtitle:
                                  "Hát karaoke trực tiếp Full HD ngay trên điện thoại / máy tính bảng, có tắt lời hát",
                              icon: Icons.mic_external_on_rounded,
                              colors: const [
                                Color(0xFF880E4F),
                                Color(0xFF311B92),
                              ],
                              accent: Colors.pinkAccent,
                              badge: "Full HD 1080p",
                              onTap: () {
                                setState(() {
                                  _showModeSelector = false;
                                  _isDirectSingingMode = true;
                                });
                                _applyOrientationForCurrentMode();
                              },
                            ),
                          ),
                        ],
                      )
                    else ...[
                      _buildModeChoiceCard(
                        title: "CHỌN BÀI CHO TV",
                        subtitle:
                            "Tìm bài hát, chọn kênh, điều khiển phát nhạc & xếp hàng chờ trên màn hình Tivi",
                        icon: Icons.tv_rounded,
                        colors: const [
                          Color(0xFF4A148C),
                          Color(0xFF1A237E),
                        ],
                        accent: Colors.amberAccent,
                        badge: _isConnected
                            ? "TV Đã kết nối"
                            : "Điều khiển Tivi",
                        onTap: () => setState(() {
                          _showModeSelector = false;
                          _isDirectSingingMode = false;
                          _currentIndex = 0;
                        }),
                      ),
                      const SizedBox(height: 16),
                      _buildModeChoiceCard(
                        title: "CA TRỰC TIẾP TRÊN ĐIỆN THOẠI",
                        subtitle:
                            "Hát karaoke trực tiếp Full HD ngay trên điện thoại / máy tính bảng, có tắt lời hát",
                        icon: Icons.mic_external_on_rounded,
                        colors: const [
                          Color(0xFF880E4F),
                          Color(0xFF311B92),
                        ],
                        accent: Colors.pinkAccent,
                        badge: "Full HD 1080p",
                        onTap: () {
                          setState(() {
                            _showModeSelector = false;
                            _isDirectSingingMode = true;
                          });
                          _applyOrientationForCurrentMode();
                        },
                      ),
                    ],
                    const SizedBox(height: 18),

                    InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => setState(() {
                        _showModeSelector = false;
                        _isDirectSingingMode = false;
                        _currentIndex = 3;
                      }),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 14),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: Colors.cyanAccent.withOpacity(0.45)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.cyanAccent.withOpacity(0.16),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(Icons.tune_rounded,
                                  color: Colors.cyanAccent, size: 24),
                            ),
                            const SizedBox(width: 14),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    "CÀI ĐẶT APP BAOKARA TRÊN TV",
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  SizedBox(height: 2),
                                  Text(
                                    "Đổi lời chào, chữ chạy, độ nét 1080p, ảnh nền chờ & tự mở khi bật TV",
                                    style: TextStyle(
                                        color: Colors.white60, fontSize: 11.5),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(Icons.arrow_forward_ios_rounded,
                                color: Colors.cyanAccent, size: 18),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildModeChoiceCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required List<Color> colors,
    required Color accent,
    required String badge,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: colors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: accent.withOpacity(0.65), width: 1.5),
          boxShadow: [
            BoxShadow(
              color: colors.first.withOpacity(0.45),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: accent.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(icon, color: accent, size: 32),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.black38,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: accent.withOpacity(0.5)),
                  ),
                  child: Text(
                    badge,
                    style: TextStyle(
                      color: accent,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Text(
                  "Mở ngay",
                  style: TextStyle(
                    color: accent,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.arrow_forward_rounded, color: accent, size: 18),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopControlBar() {
    final bool playing = _isUnifiedPlaying;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (kIsAllInOneFlavor) ...[
                InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: () {
                    setState(() => _showModeSelector = true);
                    _applyOrientationForCurrentMode();
                  },
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.white10,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: const Icon(Icons.home_rounded,
                        color: Colors.amberAccent, size: 18),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: _showConnectionMenu,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: _isConnected
                        ? Colors.green.withOpacity(0.2)
                        : Colors.white10,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: _isConnected ? Colors.greenAccent : Colors.white24,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.router,
                        color:
                            _isConnected ? Colors.greenAccent : Colors.white70,
                        size: 17,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _isConnected
                            ? (_connectedTvCount > 1
                                ? "Đã nối $_connectedTvCount TV"
                                : "Đã nối Tivi")
                            : "Nối Tivi",
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          color: _isConnected
                              ? Colors.greenAccent
                              : Colors.white70,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_isDirectSingingMode) ...[
                const SizedBox(width: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => _setDirectTabletMode(!_isDirectTabletMode),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.cyanAccent.withOpacity(0.16),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.cyanAccent, width: 0.9),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.tablet_android,
                            color: Colors.cyanAccent, size: 15),
                        SizedBox(width: 4),
                        Text(
                          "Máy tính bảng",
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: Colors.cyanAccent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: () => _showQuickResolutionDialog(forTv: false),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.purple.withOpacity(0.45),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.amberAccent, width: 0.9),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.hd,
                            color: Colors.amberAccent, size: 15),
                        const SizedBox(width: 3),
                        Text(
                          _formatResolutionLabel(_directMaxResolution),
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontWeight: FontWeight.bold,
                            fontSize: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () =>
                      setState(() => _showDirectSettingsOverlay = true),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.white10,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: const Icon(Icons.settings,
                        color: Colors.amberAccent, size: 16),
                  ),
                ),
              ],
              if (!_isDirectSingingMode) ...[
                const SizedBox(width: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () =>
                      setState(() => _showDirectSettingsOverlay = true),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.white10,
                      borderRadius: BorderRadius.circular(20),
                      border:
                          Border.all(color: Colors.amberAccent, width: 0.9),
                    ),
                    child: const Icon(Icons.settings,
                        color: Colors.amberAccent, size: 17),
                  ),
                ),
                if (!kIsTvOnlyFlavor) ...[
                  const SizedBox(width: 6),
                  InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: _showCheerSheet,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFFE91E63), Color(0xFF9C27B0)],
                        ),
                        borderRadius: BorderRadius.circular(20),
                        border:
                            Border.all(color: Colors.amberAccent, width: 0.9),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.celebration,
                              color: Colors.amberAccent, size: 15),
                          SizedBox(width: 3),
                          Text(
                            "Cổ vũ",
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
          if (!_isDirectSingingMode)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: "Phát lại",
                  icon: const Icon(Icons.replay,
                      color: Colors.amberAccent, size: 21),
                  onPressed: _handleUnifiedReplay,
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: "Giảm âm lượng",
                  icon: const Icon(Icons.volume_down,
                      color: Colors.white, size: 22),
                  onPressed: () => _handleUnifiedVolume(-1),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: playing ? "Tạm dừng" : "Phát tiếp",
                  icon: Icon(
                    playing
                        ? Icons.pause_circle_filled
                        : Icons.play_circle_filled,
                    color: playing ? Colors.pinkAccent : Colors.greenAccent,
                    size: 27,
                  ),
                  onPressed: _handleUnifiedPlayPause,
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: "Qua bài",
                  icon: const Icon(Icons.skip_next,
                      color: Colors.white, size: 24),
                  onPressed: _handleUnifiedNext,
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: "Tăng âm lượng",
                  icon: const Icon(Icons.volume_up,
                      color: Colors.white, size: 22),
                  onPressed: () => _handleUnifiedVolume(1),
                ),
              ],
            ),
        ],
      ),
    );
  }

  void _sendCheerEffect(String effect, String text, String emoji) {
    _sendCommandToTv({
      'action': 'CHEER_EFFECT',
      'effect': effect,
      'text': text,
      'emoji': emoji,
    });
  }

  void _sendCheerWish(String text, {String emoji = '💐'}) {
    final t = text.trim();
    if (t.isEmpty) return;
    _sendCommandToTv({
      'action': 'CHEER_WISH',
      'text': t,
      'emoji': emoji,
    });
  }

  void _sendCheerHeart(String emoji) {
    _sendCommandToTv({
      'action': 'CHEER_HEART',
      'emoji': emoji,
    });
  }

  void _showCheerSheet() {
    FocusManager.instance.primaryFocus?.unfocus();
    final wishCtrl = TextEditingController();
    bool isRecording = false;
    int recordSecs = 0;
    Timer? recordTimer;

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1F103A),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> toggleVoiceRecord() async {
            if (!isRecording) {
              final micStatus = await Permission.microphone.request();
              if (!micStatus.isGranted) {
                _showSnack("Vui lòng cấp quyền Micro để ghi âm lời cổ vũ!",
                    color: Colors.orange);
                return;
              }
              try {
                await platform.invokeMethod('startCheerRecord');
                setSheetState(() {
                  isRecording = true;
                  recordSecs = 0;
                });
                recordTimer?.cancel();
                recordTimer =
                    Timer.periodic(const Duration(seconds: 1), (t) async {
                  if (!ctx.mounted) {
                    t.cancel();
                    return;
                  }
                  setSheetState(() => recordSecs++);
                  if (recordSecs >= 15) {
                    t.cancel();
                    await toggleVoiceRecord();
                  }
                });
              } catch (e) {
                _showSnack("Không thể bật Micro ghi âm!", color: Colors.red);
              }
            } else {
              recordTimer?.cancel();
              setSheetState(() => isRecording = false);
              try {
                final String b64 =
                    await platform.invokeMethod('stopCheerRecord') ?? '';
                if (b64.isNotEmpty) {
                  await _sendCommandToTv({
                    'action': 'CHEER_VOICE',
                    'audioBase64': b64,
                  });
                  _showSnack("🎙️ Đã phát lời nói lên TV!", color: Colors.green);
                } else {
                  _showSnack("⚠️ Đoạn ghi âm quá ngắn, thử lại nhé!",
                      color: Colors.orange);
                }
              } catch (_) {
                _showSnack("Lỗi gửi đoạn ghi âm!", color: Colors.red);
              }
            }
          }

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 14,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 14,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.celebration,
                                color: Colors.amberAccent, size: 22),
                            SizedBox(width: 8),
                            Text(
                              "CỔ VŨ & TƯƠNG TÁC TV",
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ],
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, color: Colors.white60),
                          onPressed: () => Navigator.pop(sheetCtx),
                        ),
                      ],
                    ),
                    const Divider(color: Colors.white24),

                    const Text(
                      "🔊 Âm thanh cổ vũ & Lời khen lên TV",
                      style: TextStyle(
                          color: Colors.amberAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _buildCheerActionChip(
                          emoji: "👏",
                          label: "Vỗ tay",
                          color: Colors.amber,
                          onTap: () => _sendCheerEffect(
                              'applause', '👏 Vỗ tay cổ vũ nhiệt tình!', '👏'),
                        ),
                        _buildCheerActionChip(
                          emoji: "😂",
                          label: "Tiếng cười",
                          color: Colors.orangeAccent,
                          onTap: () => _sendCheerEffect(
                              'laugh', '😂 Cười nghiêng ngả!', '😂'),
                        ),
                        _buildCheerActionChip(
                          emoji: "🎉",
                          label: "Hò reo",
                          color: Colors.pinkAccent,
                          onTap: () => _sendCheerEffect(
                              'cheer', '🎉 Tuyệt vời quá xá!', '🎉'),
                        ),
                        _buildCheerActionChip(
                          emoji: "🌟",
                          label: "Hát hay quá!",
                          color: Colors.cyanAccent,
                          onTap: () => _sendCheerEffect(
                              'praise', '🌟 Hát hay quá! Đỉnh của chóp!', '🌟'),
                        ),
                        _buildCheerActionChip(
                          emoji: "🏆",
                          label: "Chuẩn ca sĩ!",
                          color: Colors.greenAccent,
                          onTap: () => _sendCheerEffect(
                              'praise', '🏆 Chuẩn ca sĩ chuyên nghiệp!', '🏆'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    const Text(
                      "❤️ Thả tim & Biểu cảm lên màn hình TV",
                      style: TextStyle(
                          color: Colors.pinkAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (final item in const [
                          {'emoji': '❤️', 'label': 'Thả tim'},
                          {'emoji': '💖', 'label': 'Yêu quá'},
                          {'emoji': '🌹', 'label': 'Tặng hoa'},
                          {'emoji': '🔥', 'label': 'Quá cháy'},
                          {'emoji': '🥂', 'label': 'Cụng ly'},
                        ])
                          Expanded(
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 3),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () =>
                                    _sendCheerHeart(item['emoji'] as String),
                                child: Container(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.08),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                        color: Colors.pinkAccent
                                            .withOpacity(0.35)),
                                  ),
                                  child: Column(
                                    children: [
                                      Text(item['emoji'] as String,
                                          style: const TextStyle(fontSize: 20)),
                                      const SizedBox(height: 2),
                                      Text(
                                        item['label'] as String,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 10),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    const Text(
                      "🎙️ Ghi âm lời muốn nói & phát lên TV",
                      style: TextStyle(
                          color: Colors.cyanAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: toggleVoiceRecord,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: isRecording
                              ? Colors.redAccent.withOpacity(0.26)
                              : Colors.cyanAccent.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isRecording
                                ? Colors.redAccent
                                : Colors.cyanAccent,
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              isRecording ? Icons.stop_circle : Icons.mic,
                              color: isRecording
                                  ? Colors.redAccent
                                  : Colors.cyanAccent,
                              size: 24,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              isRecording
                                  ? "Đang ghi âm (${recordSecs}s)... Bấm để phát lên TV"
                                  : "Bấm để ghi âm lời nhắn (tối đa 15s)",
                              style: TextStyle(
                                color: isRecording
                                    ? Colors.white
                                    : Colors.cyanAccent,
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),

                    const Text(
                      "💐 Gửi lời chúc hiện lên màn hình TV",
                      style: TextStyle(
                          color: Colors.lightGreenAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final w in const [
                          {'text': 'Chúc mừng sinh nhật! 🎂', 'emoji': '🎂'},
                          {
                            'text': 'Chúc sức khỏe & hạnh phúc! 💐',
                            'emoji': '💐'
                          },
                          {'text': 'Chúc mừng năm mới! 🧧', 'emoji': '🧧'},
                          {'text': 'Quẩy hết mình đêm nay! 🥳', 'emoji': '🥳'},
                        ])
                          ActionChip(
                            backgroundColor: Colors.white10,
                            label: Text(w['text'] as String,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 11.5)),
                            onPressed: () => _sendCheerWish(
                              w['text'] as String,
                              emoji: w['emoji'] as String,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: wishCtrl,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 13),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: "Nhập lời chúc muốn hiện lên TV...",
                              hintStyle: const TextStyle(
                                  color: Colors.white54, fontSize: 12),
                              filled: true,
                              fillColor: Colors.white10,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.pinkAccent,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          onPressed: () {
                            final txt = wishCtrl.text.trim();
                            if (txt.isEmpty) return;
                            _sendCheerWish(txt, emoji: '💐');
                            wishCtrl.clear();
                            _showSnack("💐 Đã gửi lời chúc lên TV!",
                                color: Colors.green);
                          },
                          icon: const Icon(Icons.send, size: 16),
                          label: const Text("Gửi"),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ).whenComplete(() {
      recordTimer?.cancel();
      if (isRecording) {
        platform.invokeMethod('cancelCheerRecord').catchError((_) {});
      }
    });
  }

  Widget _buildCheerActionChip({
    required String emoji,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: color.withOpacity(0.18),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withOpacity(0.65)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 16)),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFancySearchBar() {
    final bool vocalOffActive =
        (_isDirectSingingMode && _directCurrentSong != null)
            ? _isDirectVocalOff
            : _tvVocalOff;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: Container(
              height: 38,
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.16),
                borderRadius: BorderRadius.circular(22),
                border: _isListening
                    ? Border.all(color: Colors.redAccent, width: 1.5)
                    : null,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const SizedBox(width: 4),
                  InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: _toggleKaraokeMusicMode,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 34,
                          height: 26,
                          child: Transform.scale(
                            scale: 0.68,
                            child: Switch(
                              value: _isKaraokeMode,
                              onChanged: (_) => _toggleKaraokeMusicMode(),
                              activeColor: Colors.deepPurpleAccent,
                            ),
                          ),
                        ),
                        Text(
                          _isKaraokeMode ? "Karaoke" : "Music",
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: _isKaraokeMode
                                ? Colors.white70
                                : Colors.cyanAccent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      textAlignVertical: TextAlignVertical.center,
                      onChanged: _triggerLiveSearch,
                      onSubmitted: (q) =>
                          _searchYouTube(q, keepCurrentTab: _isDirectSingingMode),
                      style: TextStyle(
                        color: _isListening ? Colors.greenAccent : Colors.white,
                        fontSize: 13,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: _isListening
                            ? "Đang nghe..."
                            : (_isKaraokeMode
                                ? "Tìm bài karaoke..."
                                : "Tìm bài nhạc có lời..."),
                        hintStyle: TextStyle(
                            color: _isListening
                                ? Colors.redAccent
                                : Colors.white54,
                            fontSize: 12),
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 8),
                      ),
                    ),
                  ),
                  if (_searchController.text.isNotEmpty && !_isListening)
                    GestureDetector(
                      onTap: () {
                        setState(() => _searchController.clear());
                        FocusManager.instance.primaryFocus?.unfocus();
                        _loadSuggestedNewSongs(shuffleQueries: true);
                      },
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4),
                        child:
                            Icon(Icons.close, color: Colors.white70, size: 17),
                      ),
                    ),
                  GestureDetector(
                    onTap: _toggleMicrophone,
                    child: Container(
                      margin: const EdgeInsets.only(right: 4),
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color:
                            _isListening ? Colors.redAccent : Colors.transparent,
                      ),
                      child: Icon(
                        _isListening ? Icons.mic_off : Icons.mic,
                        size: 18,
                        color: _isListening ? Colors.white : Colors.white70,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: _showPhoneGenreDialog,
            child: Container(
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(
                color: Colors.purple.withOpacity(0.28),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.purpleAccent.withOpacity(0.7)),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.category_rounded,
                      color: Colors.amberAccent, size: 15),
                  SizedBox(width: 4),
                  Text(
                    "Thể loại",
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryChips({bool keepTab = false}) {
    final cats = ["Đề xuất mới", "Bolero", "Nhạc vàng", "Nhạc trẻ", "Tone Nữ", "Tone Nam", "Song ca"];
    return SizedBox(
      height: 40,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
        itemCount: cats.length,
        itemBuilder: (context, i) {
          final isSuggestChip = i == 0;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              label: Text(cats[i], style: const TextStyle(fontSize: 11.5)),
              backgroundColor: (isSuggestChip && _isShowingSuggestions)
                  ? Colors.purple
                  : Colors.white12,
              onPressed: () {
                FocusManager.instance.primaryFocus?.unfocus();
                if (isSuggestChip) {
                  _searchController.clear();
                  _loadSuggestedNewSongs(shuffleQueries: true);
                } else {
                  _searchYouTube(cats[i], keepCurrentTab: keepTab);
                }
              },
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20)),
            ),
          );
        },
      ),
    );
  }

  Widget _buildDirectTabletKtvScaffold() {
    final bool playing = _isUnifiedPlaying;
    final bool vocalOffActive =
        _directCurrentSong != null ? _isDirectVocalOff : _tvVocalOff;
    final String nextTitle = _directQueue.isNotEmpty
        ? (_directQueue.first['title']?.toString() ?? 'Không')
        : 'Chưa có bài trong hàng chờ';
    final ctrl = _directController;

    Widget topNavPill({
      required IconData icon,
      required String label,
      required bool active,
      required VoidCallback onTap,
      int badge = 0,
    }) {
      return InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: active
                ? Colors.amberAccent.withOpacity(0.22)
                : Colors.white.withOpacity(0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? Colors.amberAccent : Colors.white24,
              width: 0.9,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Badge(
                isLabelVisible: badge > 0,
                label: Text("$badge", style: const TextStyle(fontSize: 8.5)),
                backgroundColor: Colors.pinkAccent,
                child: Icon(icon,
                    size: 14,
                    color: active ? Colors.amberAccent : Colors.white),
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: active ? Colors.amberAccent : Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget compactDeckBtn({
      required IconData icon,
      required String label,
      required VoidCallback onTap,
      bool active = false,
      Color activeColor = Colors.amberAccent,
    }) {
      final c = active ? activeColor : Colors.white;
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            decoration: BoxDecoration(
              color: active
                  ? activeColor.withOpacity(0.16)
                  : Colors.white.withOpacity(0.06),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: active ? activeColor.withOpacity(0.7) : Colors.white12,
                width: 0.7,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: c, size: 16),
                const SizedBox(height: 1),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c,
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: (_remoteThemes[_remoteThemeIndex]['tabletBg']
                as List<Color>),
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              // THANH TRÊN CÙNG: LOGO + TRANG CHỦ, ĐÃ CHỌN, CA SĨ, THỂ LOẠI + NỐI TV + ĐIỆN THOẠI
              Container(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.28),
                  border: const Border(
                    bottom: BorderSide(color: Colors.white12, width: 0.8),
                  ),
                ),
                child: Row(
                  children: [
                    InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: kIsAllInOneFlavor
                          ? () {
                              setState(() => _showModeSelector = true);
                              _applyOrientationForCurrentMode();
                            }
                          : null,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildDynamicAppLogo(size: 26, radius: 7),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                colors: [Color(0xFF00E676), Color(0xFF00B0FF)],
                              ),
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: const Text(
                              "BAOKARA",
                              style: TextStyle(
                                color: Colors.black,
                                fontWeight: FontWeight.w900,
                                fontSize: 12,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            topNavPill(
                              icon: Icons.library_music_rounded,
                              label: "DS bài hát",
                              active: _tabletLeftView == 'songs' &&
                                  _directSubTab == 0,
                              onTap: () {
                                setState(() {
                                  _tabletLeftView = 'songs';
                                  _directSubTab = 0;
                                });
                                if (_tabletCategory != "Yêu thích" &&
                                    _tabletCategory != "Lịch sử") {
                                  _loadSuggestedNewSongs(shuffleQueries: true);
                                }
                              },
                            ),
                            const SizedBox(width: 6),
                            topNavPill(
                              icon: Icons.queue_music_rounded,
                              label: "Đã chọn",
                              badge: _directQueue.length,
                              active: _tabletLeftView == 'queue' ||
                                  _directSubTab == 1,
                              onTap: () => setState(() {
                                final toQueue = !(_tabletLeftView == 'queue' ||
                                    _directSubTab == 1);
                                _tabletLeftView = toQueue ? 'queue' : 'songs';
                                _directSubTab = toQueue ? 1 : 0;
                              }),
                            ),
                            const SizedBox(width: 6),
                            topNavPill(
                              icon: Icons.person_search_rounded,
                              label: "Ca sĩ",
                              active: _tabletLeftView == 'singers',
                              onTap: () => setState(() {
                                _tabletLeftView = 'singers';
                                _directSubTab = 0;
                              }),
                            ),
                            const SizedBox(width: 6),
                            topNavPill(
                              icon: Icons.category_rounded,
                              label: "Thể loại",
                              active: _tabletLeftView == 'genres',
                              onTap: () => setState(() {
                                _tabletLeftView = 'genres';
                                _directSubTab = 0;
                              }),
                            ),
                            const SizedBox(width: 6),
                            topNavPill(
                              icon: Icons.hd_rounded,
                              label: _formatResolutionLabel(_directMaxResolution),
                              active: false,
                              onTap: () =>
                                  _showQuickResolutionDialog(forTv: false),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: _showConnectionMenu,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: _isConnected
                              ? Colors.green.withOpacity(0.2)
                              : Colors.white10,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: _isConnected
                                ? Colors.greenAccent
                                : Colors.white24,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.router,
                                size: 14,
                                color: _isConnected
                                    ? Colors.greenAccent
                                    : Colors.white70),
                            const SizedBox(width: 4),
                            Text(
                              _isConnected
                                  ? (_connectedTvCount > 1
                                      ? "Đã nối $_connectedTvCount TV"
                                      : "Đã nối Tivi")
                                  : "Nối Tivi",
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: _isConnected
                                    ? Colors.greenAccent
                                    : Colors.white70,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => _setDirectTabletMode(false),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.amberAccent.withOpacity(0.16),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.amberAccent),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.phone_android,
                                color: Colors.amberAccent, size: 14),
                            SizedBox(width: 4),
                            Text(
                              "Điện thoại",
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.amberAccent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () =>
                          setState(() => _showDirectSettingsOverlay = true),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white10,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.settings,
                                color: Colors.amberAccent, size: 14),
                            SizedBox(width: 4),
                            Text(
                              "Cài đặt",
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // THÂN CHÍNH 2 CỘT: TRÁI (DANH SÁCH BÀI / CA SĨ / THỂ LOẠI) - PHẢI (VIDEO + TUA + ĐIỀU KHIỂN + KARAOKE/TÌM KIẾM + PHÍM ẢO)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 10, 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // CỘT TRÁI (58%): DANH MỤC + LƯỚI 3 CỘT
                      Expanded(
                        flex: 58,
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF192978).withOpacity(0.45),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Column(
                            children: [
                              SizedBox(
                                height: 30,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    for (final cat in const [
                                      "Gợi ý",
                                      "Tất cả",
                                      "Bài mới",
                                      "Phổ biến",
                                      "Yêu thích",
                                      "Lịch sử",
                                    ])
                                      Padding(
                                        padding:
                                            const EdgeInsets.only(right: 6),
                                        child: InkWell(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          onTap: () =>
                                              _selectTabletDsCategory(cat),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 10, vertical: 4),
                                            decoration: BoxDecoration(
                                              color: (_tabletLeftView ==
                                                          'songs' &&
                                                      _directSubTab == 0 &&
                                                      _tabletCategory == cat)
                                                  ? Colors.white
                                                      .withOpacity(0.18)
                                                  : Colors.transparent,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: (_tabletLeftView ==
                                                          'songs' &&
                                                      _directSubTab == 0 &&
                                                      _tabletCategory == cat)
                                                  ? Border.all(
                                                      color: _isKaraokeMode
                                                          ? Colors.amberAccent
                                                          : Colors.redAccent,
                                                      width: 1)
                                                  : null,
                                            ),
                                            child: Center(
                                              child: Text(
                                                cat,
                                                style: TextStyle(
                                                  color: (_tabletLeftView ==
                                                              'songs' &&
                                                          _directSubTab == 0 &&
                                                          _tabletCategory ==
                                                              cat)
                                                      ? (_isKaraokeMode
                                                          ? Colors.amberAccent
                                                          : Colors.redAccent)
                                                      : Colors.white,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 6),
                              Expanded(
                                child: (_tabletLeftView == 'queue' ||
                                        _directSubTab == 1)
                                    ? _buildTabletQueueGrid()
                                    : (_tabletLeftView == 'singers'
                                        ? _buildTabletSingersGrid()
                                        : (_tabletLeftView == 'genres'
                                            ? _buildTabletGenresGrid()
                                            : (_tabletCategory == "Yêu thích"
                                                ? _buildTabletSavedListGrid(
                                                    _directFavorites,
                                                    emptyText:
                                                        "Chưa có bài hát yêu thích nào (Bấm ❤️ trên bài hát để lưu)",
                                                  )
                                                : (_tabletCategory == "Lịch sử"
                                                    ? _buildTabletSavedListGrid(
                                                        _directHistory,
                                                        emptyText:
                                                            "Chưa có lịch sử bài hát đã phát",
                                                      )
                                                    : _buildTabletSearchGrid())))),
                              ),
                              const SizedBox(height: 4),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Expanded(
                                    child: Text(
                                      "* Chạm bài hát để đưa vào danh sách đợi, bấm ▶ để phát ngay",
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white60,
                                        fontSize: 10.5,
                                      ),
                                    ),
                                  ),
                                  InkWell(
                                    borderRadius: BorderRadius.circular(14),
                                    onTap: () {
                                      setState(() {
                                        _tabletLeftView = 'songs';
                                        _directSubTab = 0;
                                      });
                                      _loadSuggestedNewSongs(
                                          shuffleQueries: true);
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: Colors.pinkAccent
                                            .withOpacity(0.25),
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(
                                            color: Colors.pinkAccent),
                                      ),
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.refresh,
                                              color: Colors.white, size: 13),
                                          SizedBox(width: 4),
                                          Text(
                                            "Đổi đề xuất",
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),

                      // CỘT PHẢI (42%): VIDEO + THANH KÉO TUA + CÁC NÚT ĐIỀU KHIỂN + NÚT KARAOKE/TÌM KIẾM + PHÍM ẢO
                      Expanded(
                        flex: 42,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildDirectVideoStage(borderRadius: 10),
                            if (ctrl != null && ctrl.value.isInitialized)
                              ValueListenableBuilder<VideoPlayerValue>(
                                valueListenable: ctrl,
                                builder: (context, val, _) {
                                  final durMs = val.duration.inMilliseconds;
                                  final posMs = val.position.inMilliseconds
                                      .clamp(0, durMs > 0 ? durMs : 1);
                                  return SizedBox(
                                    height: 24,
                                    child: Row(
                                      children: [
                                        Text(
                                          _formatDuration(val.position),
                                          style: const TextStyle(
                                              color: Colors.white70,
                                              fontSize: 10),
                                        ),
                                        Expanded(
                                          child: SliderTheme(
                                            data: SliderTheme.of(context)
                                                .copyWith(
                                              trackHeight: 3,
                                              thumbShape:
                                                  const RoundSliderThumbShape(
                                                      enabledThumbRadius: 5.5),
                                              overlayShape:
                                                  const RoundSliderOverlayShape(
                                                      overlayRadius: 10),
                                            ),
                                            child: Slider(
                                              activeColor: Colors.amberAccent,
                                              inactiveColor: Colors.white24,
                                              min: 0,
                                              max: durMs > 0
                                                  ? durMs.toDouble()
                                                  : 1.0,
                                              value: posMs.toDouble(),
                                              onChanged: durMs > 0
                                                  ? (v) => _seekDirectAndSyncTv(
                                                      v.round())
                                                  : null,
                                              onChangeEnd: durMs > 0
                                                  ? (v) => _seekDirectAndSyncTv(
                                                      v.round(),
                                                      syncImmediate: true)
                                                  : null,
                                            ),
                                          ),
                                        ),
                                        Text(
                                          _formatDuration(val.duration),
                                          style: const TextStyle(
                                              color: Colors.white70,
                                              fontSize: 10),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            const SizedBox(height: 4),
                            // CÁC NÚT ĐIỀU KHIỂN NẰM TRÊN THANH TÌM KIẾM
                            Row(
                              children: [
                                compactDeckBtn(
                                  icon: vocalOffActive
                                      ? Icons.voice_over_off
                                      : Icons.record_voice_over,
                                  label: vocalOffActive ? "Tắt lời" : "Có lời",
                                  active: vocalOffActive,
                                  activeColor: Colors.cyanAccent,
                                  onTap: _toggleUnifiedVocalOff,
                                ),
                                const SizedBox(width: 4),
                                compactDeckBtn(
                                  icon: _isDirectMuted
                                      ? Icons.volume_off
                                      : Icons.volume_up,
                                  label: _isDirectMuted ? "Tắt loa" : "Loa máy",
                                  active: _isDirectMuted,
                                  activeColor: Colors.orangeAccent,
                                  onTap: _toggleDirectMute,
                                ),
                                const SizedBox(width: 4),
                                compactDeckBtn(
                                  icon: Icons.volume_down,
                                  label: "Giảm",
                                  onTap: () => _handleUnifiedVolume(-1),
                                ),
                                const SizedBox(width: 4),
                                compactDeckBtn(
                                  icon: playing ? Icons.pause : Icons.play_arrow,
                                  label: playing ? "Dừng" : "Phát",
                                  active: playing,
                                  activeColor: Colors.greenAccent,
                                  onTap: _handleUnifiedPlayPause,
                                ),
                                const SizedBox(width: 4),
                                compactDeckBtn(
                                  icon: Icons.volume_up,
                                  label: "Tăng",
                                  onTap: () => _handleUnifiedVolume(1),
                                ),
                                const SizedBox(width: 4),
                                compactDeckBtn(
                                  icon: Icons.replay,
                                  label: "Phát lại",
                                  onTap: _replayDirectFromStart,
                                ),
                                const SizedBox(width: 4),
                                compactDeckBtn(
                                  icon: Icons.skip_next,
                                  label: "Qua bài",
                                  onTap: _handleUnifiedNext,
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            // NÚT KARAOKE / MUSIC DỜI XUỐNG NẰM NGANG THANH TÌM KIẾM
                            Row(
                              children: [
                                InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () {
                                    final bool nextKaraoke = !_isKaraokeMode;
                                    setState(() {
                                      _tabletLeftView = 'songs';
                                      _directSubTab = 0;
                                      _isKaraokeMode = nextKaraoke;
                                    });
                                    final q = _searchController.text.trim();
                                    if (q.isNotEmpty) {
                                      _searchYouTube(q, keepCurrentTab: true);
                                    } else if (_tabletCategory != "Yêu thích" &&
                                        _tabletCategory != "Lịch sử") {
                                      _selectTabletDsCategory(_tabletCategory);
                                    }
                                  },
                                  child: Container(
                                    height: 34,
                                    padding: const EdgeInsets.only(
                                        left: 2, right: 8),
                                    decoration: BoxDecoration(
                                      color: _isKaraokeMode
                                          ? Colors.amber
                                          : Colors.redAccent,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SizedBox(
                                          width: 34,
                                          height: 24,
                                          child: Transform.scale(
                                            scale: 0.65,
                                            child: Switch(
                                              value: _isKaraokeMode,
                                              onChanged: (_) {
                                                final bool nextKaraoke =
                                                    !_isKaraokeMode;
                                                setState(() {
                                                  _tabletLeftView = 'songs';
                                                  _directSubTab = 0;
                                                  _isKaraokeMode = nextKaraoke;
                                                });
                                                final q = _searchController.text
                                                    .trim();
                                                if (q.isNotEmpty) {
                                                  _searchYouTube(q,
                                                      keepCurrentTab: true);
                                                } else if (_tabletCategory !=
                                                        "Yêu thích" &&
                                                    _tabletCategory !=
                                                        "Lịch sử") {
                                                  _selectTabletDsCategory(
                                                      _tabletCategory);
                                                }
                                              },
                                              activeColor: Colors.black,
                                              activeTrackColor:
                                                  Colors.black26,
                                              inactiveThumbColor: Colors.white,
                                              inactiveTrackColor:
                                                  Colors.black26,
                                            ),
                                          ),
                                        ),
                                        Text(
                                          _isKaraokeMode ? "Karaoke" : "Music",
                                          style: TextStyle(
                                            color: _isKaraokeMode
                                                ? Colors.black
                                                : Colors.white,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Container(
                                    height: 34,
                                    decoration: BoxDecoration(
                                      color: Colors.black.withOpacity(0.35),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: _isListening
                                            ? Colors.redAccent
                                            : Colors.white24,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: TextField(
                                            controller: _searchController,
                                            readOnly: _showTabletKeyboard,
                                            onChanged: _triggerLiveSearch,
                                            onSubmitted: (q) => _searchYouTube(
                                                q,
                                                keepCurrentTab: true),
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 12.5,
                                            ),
                                            decoration: InputDecoration(
                                              isDense: true,
                                              hintText: _isListening
                                                  ? "Đang nghe..."
                                                  : "Nhập tên bài hoặc chữ đầu...",
                                              hintStyle: TextStyle(
                                                color: _isListening
                                                    ? Colors.redAccent
                                                    : Colors.white54,
                                                fontSize: 11.5,
                                              ),
                                              border: InputBorder.none,
                                              contentPadding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 7),
                                            ),
                                          ),
                                        ),
                                        InkWell(
                                          onTap: _toggleMicrophone,
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 5),
                                            child: Icon(
                                              _isListening
                                                  ? Icons.mic_off
                                                  : Icons.mic,
                                              color: _isListening
                                                  ? Colors.redAccent
                                                  : Colors.white70,
                                              size: 17,
                                            ),
                                          ),
                                        ),
                                        InkWell(
                                          onTap: () {
                                            setState(() =>
                                                _searchController.clear());
                                          },
                                          child: Container(
                                            height: 34,
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 10),
                                            decoration: const BoxDecoration(
                                              color: Color(0xFF28356E),
                                              borderRadius:
                                                  BorderRadius.horizontal(
                                                      right:
                                                          Radius.circular(7)),
                                            ),
                                            alignment: Alignment.center,
                                            child: const Text(
                                              "Xóa",
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (_getInitialsSuggestions(_searchController.text)
                                .isNotEmpty) ...[
                              const SizedBox(height: 4),
                              SizedBox(
                                height: 24,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    for (final sug in _getInitialsSuggestions(
                                        _searchController.text))
                                      Padding(
                                        padding:
                                            const EdgeInsets.only(right: 6),
                                        child: InkWell(
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          onTap: () => _searchYouTube(sug,
                                              keepCurrentTab: true),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 9, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: Colors.amber
                                                  .withOpacity(0.22),
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                  color: Colors.amberAccent,
                                                  width: 0.8),
                                            ),
                                            child: Text(
                                              sug,
                                              style: const TextStyle(
                                                color: Colors.amberAccent,
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                            const SizedBox(height: 5),
                            if (_showTabletKeyboard)
                              Expanded(child: _buildTabletKtvKeyboard())
                            else
                              Expanded(
                                child: Center(
                                  child: OutlinedButton.icon(
                                    onPressed: () => setState(
                                        () => _showTabletKeyboard = true),
                                    icon: const Icon(Icons.keyboard,
                                        color: Colors.amberAccent),
                                    label: const Text(
                                      "Hiện bàn phím tìm kiếm",
                                      style: TextStyle(color: Colors.white),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // THANH THÔNG BÁO BÀI TIẾP THEO DỜI XUỐNG DƯỚI NÚT ĐỔI ĐỀ XUẤT VÀ PHÍM ẢO
              Container(
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFF0A1446).withOpacity(0.95),
                  border: const Border(
                    top: BorderSide(color: Colors.white12, width: 0.8),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.equalizer,
                        color: Colors.amberAccent, size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        "Tiếp theo: $nextTitle",
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showPhoneGenreDialog() {
    FocusManager.instance.primaryFocus?.unfocus();
    final year = DateTime.now().year;
    final genres = [
      {"title": "Nhạc mới", "icon": Icons.fiber_new_rounded, "kq": "karaoke nhạc mới nhất $year", "mq": "nhạc trẻ mới nhất $year"},
      {"title": "Remix", "icon": Icons.graphic_eq_rounded, "kq": "karaoke nhạc remix", "mq": "nhạc remix hay nhất"},
      {"title": "Nhạc trẻ", "icon": Icons.music_note_rounded, "kq": "karaoke nhạc trẻ hay nhất", "mq": "nhạc trẻ hay nhất"},
      {"title": "Bolero", "icon": Icons.favorite_rounded, "kq": "karaoke bolero trữ tình", "mq": "nhạc bolero trữ tình"},
      {"title": "Nhạc vàng", "icon": Icons.album_rounded, "kq": "karaoke nhạc vàng", "mq": "liên khúc nhạc vàng"},
      {"title": "Song ca", "icon": Icons.people_rounded, "kq": "karaoke song ca hay nhất", "mq": "nhạc song ca trữ tình"},
      {"title": "Vinahouse", "icon": Icons.speaker_rounded, "kq": "karaoke vinahouse", "mq": "nonstop vinahouse"},
      {"title": "DJ", "icon": Icons.headphones_rounded, "kq": "karaoke nhạc dj", "mq": "nhạc dj hay nhất"},
      {"title": "Nhạc quê hương", "icon": Icons.landscape_rounded, "kq": "karaoke nhạc quê hương", "mq": "nhạc quê hương trữ tình"},
      {"title": "Nhạc trữ tình", "icon": Icons.nightlight_round, "kq": "karaoke nhạc trữ tình", "mq": "nhạc trữ tình hay nhất"},
    ];
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1E1336),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.purpleAccent.withOpacity(0.45)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340, maxHeight: 420),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  "Chọn Thể Loại",
                  style: TextStyle(
                    color: Colors.amberAccent,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: GridView.builder(
                    shrinkWrap: true,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      childAspectRatio: 2.8,
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 8,
                    ),
                    itemCount: genres.length,
                    itemBuilder: (_, i) {
                      final g = genres[i];
                      return InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          Navigator.pop(ctx);
                          final q = (_isKaraokeMode ? g['kq'] : g['mq']) as String;
                          _searchYouTube(q, keepCurrentTab: _isDirectSingingMode);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Row(
                            children: [
                              Icon(g['icon'] as IconData,
                                  color: Colors.amberAccent, size: 17),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  g['title'] as String,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _prefetchSingerAvatar(String singerName) async {
    if (_singerAvatarCache.containsKey(singerName) ||
        _singerAvatarLoading.contains(singerName)) {
      return;
    }
    _singerAvatarLoading.add(singerName);
    try {
      final results = await _fastYouTubeSearch("ca sĩ $singerName");
      if (results.isNotEmpty) {
        final thumb = results.first.thumbnails.mediumResUrl;
        if (thumb.isNotEmpty && mounted) {
          setState(() => _singerAvatarCache[singerName] = thumb);
        }
      }
    } catch (_) {
    } finally {
      _singerAvatarLoading.remove(singerName);
    }
  }

  Widget _buildTabletSingersGrid() {
    const singers = [
      "Lệ Quyên",
      "Quang Lê",
      "Mạnh Quỳnh",
      "Phi Nhung",
      "Đan Trường",
      "Cẩm Ly",
      "Trường Vũ",
      "Như Quỳnh",
      "Mỹ Tâm",
      "Quang Dũng",
      "Đàm Vĩnh Hưng",
      "Dương Ngọc Thái",
      "Sơn Tùng M-TP",
      "Hòa Minzy",
      "Phan Mạnh Quỳnh",
      "Bùi Anh Tuấn",
      "Hồ Ngọc Hà",
      "Trịnh Công Sơn",
    ];
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 2.3,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: singers.length,
      itemBuilder: (context, i) {
        final name = singers[i];
        final avatarUrl = _singerAvatarCache[name] ?? '';
        if (avatarUrl.isEmpty && !_singerAvatarLoading.contains(name)) {
          Future.microtask(() => _prefetchSingerAvatar(name));
        }
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            setState(() {
              _tabletLeftView = 'songs';
              _directSubTab = 0;
            });
            _searchYouTube(
              _isKaraokeMode ? "$name karaoke" : name,
              keepCurrentTab: true,
            );
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  const Color(0xFF1F2F8A).withOpacity(0.85),
                  const Color(0xFF2D1B5E).withOpacity(0.85),
                ],
              ),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white12),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: Colors.amberAccent,
                  child: avatarUrl.isNotEmpty
                      ? ClipOval(
                          child: Image.network(
                            avatarUrl,
                            width: 40,
                            height: 40,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => const Icon(
                              Icons.person,
                              color: Colors.black,
                              size: 20,
                            ),
                          ),
                        )
                      : const Icon(Icons.person, color: Colors.black, size: 20),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _selectTabletDsCategory(String cat) {
    final year = DateTime.now().year;
    setState(() {
      _tabletLeftView = 'songs';
      _directSubTab = 0;
      _tabletCategory = cat;
    });
    if (cat == "Gợi ý") {
      _loadSuggestedNewSongs(shuffleQueries: false);
    } else if (cat == "Tất cả") {
      _searchYouTube(
        _isKaraokeMode
            ? "karaoke tổng hợp hay nhất $year"
            : "nhạc việt hay nhất $year official mv",
        keepCurrentTab: true,
      );
    } else if (cat == "Bài mới") {
      _searchYouTube(
        _isKaraokeMode
            ? "karaoke nhạc mới nhất $year"
            : "nhạc mới phát hành $year official mv",
        keepCurrentTab: true,
      );
    } else if (cat == "Phổ biến") {
      _searchYouTube(
        _isKaraokeMode
            ? "karaoke được hát nhiều nhất thịnh hành"
            : "nhạc việt thịnh hành top hit",
        keepCurrentTab: true,
      );
    }
  }

  Widget _buildTabletSavedListGrid(
    List<Map<String, dynamic>> items, {
    required String emptyText,
  }) {
    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            emptyText,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white60, fontSize: 13),
          ),
        ),
      );
    }
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 1.08,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final song = Map<String, dynamic>.from(items[i]);
        final id = song['id']?.toString() ?? '';
        final isFav = _isDirectFavorite(id);
        return InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _addToDirectQueue(song),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF0E184E).withOpacity(0.82),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(8)),
                        child: Image.network(
                          song['thumb']?.toString() ?? '',
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            color: Colors.black38,
                            child: const Icon(Icons.music_video,
                                color: Colors.white54),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 4,
                        top: 4,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => _toggleDirectFavorite(song),
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: const BoxDecoration(
                              color: Colors.black54,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              isFav ? Icons.favorite : Icons.favorite_border,
                              color: isFav ? Colors.pinkAccent : Colors.white70,
                              size: 14,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        right: 4,
                        bottom: 4,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => _playDirectNow(song, jumpToTab: false),
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: Colors.green.withOpacity(0.88),
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: Colors.white70, width: 0.9),
                            ),
                            child: const Icon(Icons.play_arrow_rounded,
                                color: Colors.white, size: 17),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    song['title']?.toString() ?? '',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTabletGenresGrid() {
    final year = DateTime.now().year;
    final genres = [
      {
        "title": "Nhạc mới",
        "icon": Icons.fiber_new_rounded,
        "kq": "karaoke nhạc mới nhất $year",
        "mq": "nhạc trẻ mới nhất $year",
      },
      {
        "title": "Remix",
        "icon": Icons.graphic_eq_rounded,
        "kq": "karaoke nhạc remix",
        "mq": "nhạc remix hay nhất",
      },
      {
        "title": "Nhạc trẻ",
        "icon": Icons.music_note_rounded,
        "kq": "karaoke nhạc trẻ hay nhất",
        "mq": "nhạc trẻ hay nhất",
      },
      {
        "title": "Bolero",
        "icon": Icons.favorite_rounded,
        "kq": "karaoke bolero trữ tình",
        "mq": "nhạc bolero trữ tình",
      },
      {
        "title": "Nhạc vàng",
        "icon": Icons.album_rounded,
        "kq": "karaoke nhạc vàng",
        "mq": "liên khúc nhạc vàng",
      },
      {
        "title": "Song ca",
        "icon": Icons.people_rounded,
        "kq": "karaoke song ca hay nhất",
        "mq": "nhạc song ca trữ tình",
      },
      {
        "title": "Vinahouse",
        "icon": Icons.speaker_rounded,
        "kq": "karaoke vinahouse",
        "mq": "nonstop vinahouse",
      },
      {
        "title": "DJ",
        "icon": Icons.headphones_rounded,
        "kq": "karaoke nhạc dj",
        "mq": "nhạc dj hay nhất",
      },
      {
        "title": "Nhạc quê hương",
        "icon": Icons.landscape_rounded,
        "kq": "karaoke nhạc quê hương",
        "mq": "nhạc quê hương trữ tình",
      },
      {
        "title": "Nhạc trữ tình",
        "icon": Icons.nightlight_round,
        "kq": "karaoke nhạc trữ tình",
        "mq": "nhạc trữ tình hay nhất",
      },
      {
        "title": "Acoustic",
        "icon": Icons.piano_rounded,
        "kq": "karaoke acoustic guitar",
        "mq": "nhạc acoustic việt",
      },
      {
        "title": "Nhạc thiếu nhi",
        "icon": Icons.child_care_rounded,
        "kq": "karaoke thiếu nhi vui nhộn",
        "mq": "nhạc thiếu nhi sôi động",
      },
    ];
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 2.3,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: genres.length,
      itemBuilder: (context, i) {
        final g = genres[i];
        final title = g['title'] as String;
        final icon = g['icon'] as IconData;
        final query =
            (_isKaraokeMode ? g['kq'] : g['mq']) as String;
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            setState(() {
              _tabletLeftView = 'songs';
              _directSubTab = 0;
              _tabletCategory = "Tất cả";
            });
            _searchYouTube(query, keepCurrentTab: true);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  const Color(0xFF1A3A7A).withOpacity(0.85),
                  const Color(0xFF121C54).withOpacity(0.85),
                ],
              ),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.cyanAccent.withOpacity(0.35)),
            ),
            child: Row(
              children: [
                Icon(icon, color: Colors.amberAccent, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTabletSearchGrid() {
    if (_isSearching && _searchResults.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.amberAccent),
      );
    }
    if (_searchResults.isEmpty) {
      return const Center(
        child: Text(
          "Không có bài hát nào",
          style: TextStyle(color: Colors.white60, fontSize: 13),
        ),
      );
    }
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 1.08,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: _searchResults.length,
      itemBuilder: (context, i) {
        final v = _searchResults[i];
        final song = {
          'id': v.id.value,
          'title': v.title,
          'thumb': v.thumbnails.highResUrl,
        };
        return InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _addToDirectQueue(song),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF0E184E).withOpacity(0.82),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(8)),
                        child: Image.network(
                          song['thumb']!,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            color: Colors.black38,
                            child: const Icon(Icons.music_video,
                                color: Colors.white54),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 4,
                        top: 4,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => _toggleDirectFavorite(song),
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: const BoxDecoration(
                              color: Colors.black54,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              _isDirectFavorite(song['id']!)
                                  ? Icons.favorite
                                  : Icons.favorite_border,
                              color: _isDirectFavorite(song['id']!)
                                  ? Colors.pinkAccent
                                  : Colors.white70,
                              size: 14,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        right: 4,
                        bottom: 4,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => _playDirectNow(song, jumpToTab: false),
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: Colors.green.withOpacity(0.88),
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: Colors.white70, width: 0.9),
                            ),
                            child: const Icon(Icons.play_arrow_rounded,
                                color: Colors.white, size: 17),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    song['title']!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showDirectQueueItemMenu(Map<String, dynamic> song, int index) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1A1042),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
              color: Colors.amberAccent.withOpacity(0.65), width: 1.2),
        ),
        child: Container(
          width: 310,
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.network(
                      song['thumb']?.toString() ?? '',
                      width: 64,
                      height: 40,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        width: 64,
                        height: 40,
                        color: Colors.black38,
                        child: const Icon(Icons.music_video,
                            color: Colors.white54, size: 18),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      song['title']?.toString() ?? '',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _buildCompactQueueActionBtn(
                      icon: Icons.play_arrow_rounded,
                      label: "Phát ngay",
                      color: Colors.greenAccent,
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() {
                          if (index >= 0 && index < _directQueue.length) {
                            _directQueue.removeAt(index);
                          }
                        });
                        _playDirectNow(song, jumpToTab: false);
                      },
                    ),
                  ),
                  if (index > 0) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: _buildCompactQueueActionBtn(
                        icon: Icons.vertical_align_top_rounded,
                        label: "Lên đầu",
                        color: Colors.amberAccent,
                        onTap: () {
                          Navigator.pop(ctx);
                          setState(() {
                            if (index > 0 && index < _directQueue.length) {
                              final item = _directQueue.removeAt(index);
                              _directQueue.insert(0, item);
                            }
                          });
                        },
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildCompactQueueActionBtn(
                      icon: Icons.delete_outline_rounded,
                      label: "Xóa",
                      color: Colors.redAccent,
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() {
                          if (index >= 0 && index < _directQueue.length) {
                            _directQueue.removeAt(index);
                          }
                        });
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCompactQueueActionBtn({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        decoration: BoxDecoration(
          color: color.withOpacity(0.16),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withOpacity(0.65), width: 1),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabletQueueGrid() {
    if (_directQueue.isEmpty) {
      return const Center(
        child: Text(
          "Danh sách đã chọn đang trống",
          style: TextStyle(color: Colors.white60, fontSize: 13),
        ),
      );
    }
    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 1.08,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: _directQueue.length,
      itemBuilder: (context, i) {
        final song = _directQueue[i];
        return InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _showDirectQueueItemMenu(song, i),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF28175C).withOpacity(0.85),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.amberAccent.withOpacity(0.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(8)),
                        child: Image.network(
                          song['thumb']?.toString() ?? '',
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            color: Colors.black38,
                            child: const Icon(Icons.music_video,
                                color: Colors.white54),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 4,
                        top: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.amberAccent,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            "#${i + 1}",
                            style: const TextStyle(
                              color: Colors.black,
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    song['title']?.toString() ?? '',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _composeKoreanJamo(String existing, String jamo) {
    const chosung = 'ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ';
    const jungsung = 'ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ';
    const jongsung = ['', 'ㄱ', 'ㄲ', 'ㄳ', 'ㄴ', 'ㄵ', 'ㄶ', 'ㄷ', 'ㄹ', 'ㄺ', 'ㄻ', 'ㄼ', 'ㄽ', 'ㄾ', 'ㄿ', 'ㅀ', 'ㅁ', 'ㅂ', 'ㅄ', 'ㅅ', 'ㅆ', 'ㅇ', 'ㅈ', 'ㅊ', 'ㅋ', 'ㅌ', 'ㅍ', 'ㅎ'];
    if (existing.isEmpty) return jamo;
    final lastCode = existing.codeUnitAt(existing.length - 1);
    final prefix = existing.substring(0, existing.length - 1);
    final lastChar = existing[existing.length - 1];

    // 1. Previous is standalone Chosung + new is Jungsung -> compose CV
    final choIdx = chosung.indexOf(lastChar);
    final jungIdx = jungsung.indexOf(jamo);
    if (choIdx >= 0 && jungIdx >= 0) {
      return prefix + String.fromCharCode(0xAC00 + choIdx * 21 * 28 + jungIdx * 28);
    }

    // 2. Previous is Hangul syllable (0xAC00..0xD7A3)
    if (lastCode >= 0xAC00 && lastCode <= 0xD7A3) {
      final syl = lastCode - 0xAC00;
      final c = syl ~/ (21 * 28);
      final j = (syl % (21 * 28)) ~/ 28;
      final k = syl % 28;
      if (k == 0) {
        final newK = jongsung.indexOf(jamo);
        if (newK > 0) {
          return prefix + String.fromCharCode(0xAC00 + c * 21 * 28 + j * 28 + newK);
        }
      } else if (jungIdx >= 0) {
        // Split jongsung into next syllable's chosung
        final jongChar = jongsung[k];
        final nextCho = chosung.indexOf(jongChar);
        if (nextCho >= 0) {
          final prevWithoutJong = String.fromCharCode(0xAC00 + c * 21 * 28 + j * 28);
          final nextSyl = String.fromCharCode(0xAC00 + nextCho * 21 * 28 + jungIdx * 28);
          return prefix + prevWithoutJong + nextSyl;
        }
      }
    }
    return existing + jamo;
  }

  Widget _buildTabletKtvKeyboard() {
    late final List<String> row1;
    late final List<String> row2;
    late final List<String> row3;

    if (_tabletKeyboardLang == 'ZH') {
      if (_tabletKeyboardSymbols) {
        row1 = const ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'];
        row2 = const ['風', '雨', '海', '山', '星', '光', '春', '秋', '雪'];
        row3 = const ['真', '美', '孤', '單', '痛', '哭', '誰'];
      } else {
        row1 = const ['我', '你', '他', '愛', '心', '的', '一', '不', '人', '有'];
        row2 = const ['天', '地', '花', '月', '夜', '情', '歌', '夢', '淚'];
        row3 = const ['好', '想', '忘', '走', '來', '去', '笑'];
      }
    } else if (_tabletKeyboardLang == 'KO') {
      if (_tabletKeyboardSymbols) {
        row1 = const ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'];
        row2 = const ['@', '#', '\$', '%', '&', '*', '-', '+', '('];
        row3 = const [')', '!', '?', ':', ';', '/', '.'];
      } else {
        row1 = const ['ㅂ', 'ㅈ', 'ㄷ', 'ㄱ', 'ㅅ', 'ㅛ', 'ㅕ', 'ㅑ', 'ㅐ', 'ㅔ'];
        row2 = const ['ㅁ', 'ㄴ', 'ㅇ', 'ㄹ', 'ㅎ', 'ㅗ', 'ㅓ', 'ㅏ', 'ㅣ'];
        row3 = const ['ㅋ', 'ㅌ', 'ㅊ', 'ㅍ', 'ㅠ', 'ㅜ', 'ㅡ'];
      }
    } else {
      row1 = _tabletKeyboardSymbols
          ? const ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0']
          : const ['Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P'];
      row2 = _tabletKeyboardSymbols
          ? const ['@', '#', '\$', '%', '&', '*', '-', '+', '(']
          : const ['A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L'];
      row3 = _tabletKeyboardSymbols
          ? const [')', '!', '?', ':', ';', '/', '.']
          : const ['Z', 'X', 'C', 'V', 'B', 'N', 'M'];
    }

    void appendChar(String ch) {
      final t = (_tabletKeyboardLang == 'KO' && !_tabletKeyboardSymbols)
          ? _composeKoreanJamo(_searchController.text, ch)
          : _searchController.text +
              ((_tabletKeyboardLang == 'VI' || _tabletKeyboardLang == 'EN')
                  ? ch.toLowerCase()
                  : ch);
      _searchController.value = TextEditingValue(
        text: t,
        selection: TextSelection.collapsed(offset: t.length),
      );
      setState(() {});
      _triggerLiveSearch(t);
    }

    void backspace() {
      final cur = _searchController.text;
      if (cur.isEmpty) return;
      final t = cur.substring(0, cur.length - 1);
      _searchController.value = TextEditingValue(
        text: t,
        selection: TextSelection.collapsed(offset: t.length),
      );
      setState(() {});
      _triggerLiveSearch(t);
    }

    Widget keyBtn(String label, {VoidCallback? onTap, Color? bg, int flex = 1, IconData? icon}) {
      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.all(2.0),
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: onTap ?? () => appendChar(label),
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: bg ?? const Color(0xFF1D2966),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Colors.white12, width: 0.7),
              ),
              child: icon != null
                  ? Icon(icon, color: Colors.white, size: 17)
                  : Text(
                      label,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
            ),
          ),
        ),
      );
    }

    return Column(
      children: [
        Expanded(
          child: Row(
            children: [for (final k in row1) keyBtn(k)],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [for (final k in row2) keyBtn(k)],
            ),
          ),
        ),
        Expanded(
          child: Row(
            children: [
              keyBtn(
                _tabletKeyboardSymbols ? "ABC" : ".#+=",
                flex: 2,
                bg: const Color(0xFF24347A),
                onTap: () => setState(
                    () => _tabletKeyboardSymbols = !_tabletKeyboardSymbols),
              ),
              for (final k in row3) keyBtn(k),
              keyBtn(
                "⌫",
                flex: 2,
                bg: const Color(0xFF24347A),
                icon: Icons.backspace_outlined,
                onTap: backspace,
              ),
            ],
          ),
        ),
        Expanded(
          child: Row(
            children: [
              keyBtn(
                "",
                flex: 1,
                bg: const Color(0xFF24347A),
                icon: Icons.keyboard_hide,
                onTap: () => setState(() => _showTabletKeyboard = false),
              ),
              keyBtn(
                _tabletKeyboardLang == 'ZH'
                    ? "🌐 中文"
                    : (_tabletKeyboardLang == 'KO'
                        ? "🌐 한국어"
                        : (_tabletKeyboardLang == 'EN'
                            ? "🌐 EN"
                            : "🌐 VI")),
                flex: 2,
                bg: const Color(0xFF283A8A),
                onTap: () {
                  const langs = ['VI', 'EN', 'ZH', 'KO'];
                  final nextIdx =
                      (langs.indexOf(_tabletKeyboardLang) + 1) % langs.length;
                  setState(() {
                    _tabletKeyboardLang = langs[nextIdx];
                    _tabletKeyboardSymbols = false;
                  });
                },
              ),
              keyBtn(
                _tabletKeyboardLang == 'ZH'
                    ? "空格"
                    : (_tabletKeyboardLang == 'KO'
                        ? "띄어쓰기"
                        : (_tabletKeyboardLang == 'EN' ? "Space" : "Dấu cách")),
                flex: 5,
                bg: const Color(0xFF1A255E),
                onTap: () => appendChar(" "),
              ),
              keyBtn(
                _tabletKeyboardLang == 'ZH'
                    ? "搜索"
                    : (_tabletKeyboardLang == 'KO'
                        ? "검색"
                        : (_tabletKeyboardLang == 'EN' ? "Search" : "Tìm")),
                flex: 2,
                bg: const Color(0xFF47632E),
                onTap: () => _searchYouTube(_searchController.text,
                    keepCurrentTab: true),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // GIAO DIỆN TAB 3: CA TRỰC TIẾP (TỰ ĐỘNG TỐI ƯU ĐIỆN THOẠI & MÁY TÍNH BẢNG)
  // ===========================================================================

  Widget _buildDirectKaraokeTab() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final bool isTabletOrWide = constraints.maxWidth >= 700;

        if (isTabletOrWide) {
          // BỐ CỤC MÁY TÍNH BẢNG / MÀN HÌNH NGANG: 2 CỘT KTV CHUYÊN NGHIỆP
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 6,
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildDirectVideoStage(borderRadius: 14),
                        const SizedBox(height: 8),
                        _buildDirectControlDeck(isWide: true),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  flex: 5,
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.05),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      children: [
                        _buildDirectSubTabSwitcher(),
                        if (_directSubTab == 0)
                          _buildCategoryChips(keepTab: true),
                        Expanded(child: _buildDirectSongAndQueuePanel()),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        // BỐ CỤC ĐIỆN THOẠI DỌC: MÀN HÌNH VIDEO TRÊN + CHỌN BÀI / HÀNG CHỜ DƯỚI
        return Column(
          children: [
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: _buildDirectVideoStage(borderRadius: 12),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: _buildDirectControlDeck(isWide: false),
            ),
            _buildDirectSubTabSwitcher(),
            Expanded(child: _buildDirectSongAndQueuePanel()),
          ],
        );
      },
    );
  }

  Widget _buildDirectVideoStage({double borderRadius = 12}) {
    final ctrl = _directController;
    final bool isReady = ctrl != null && ctrl.value.isInitialized;
    final double safeAspect = (isReady &&
            ctrl.value.size.width > 0 &&
            ctrl.value.size.height > 0)
        ? ctrl.value.aspectRatio
        : (16 / 9);

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _revealDirectStageHud,
        onDoubleTap: () {
          if (_directCurrentSong != null) _enterDirectFullscreen();
        },
        child: Container(
          color: Colors.black,
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
              if (isReady)
                Center(
                  child: AspectRatio(
                    aspectRatio: safeAspect,
                    child: VideoPlayer(ctrl),
                  ),
                )
              else if (!_isDirectLoading && _directErrorMsg == null)
                _buildDirectIdleStageWidget(),

              // Dòng chữ chạy Karaoke đầu màn hình
              if (_directCurrentSong != null && _directErrorMsg == null)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Container(
                    height: 28,
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        colors: [Colors.black87, Colors.transparent],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ),
                    ),
                    child: Marquee(
                      text: _directMarqueeText,
                      style: const TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        shadows: [
                          Shadow(
                              offset: Offset(1, 1),
                              blurRadius: 2,
                              color: Colors.black)
                        ],
                      ),
                      velocity: 38,
                      blankSpace: 100,
                    ),
                  ),
                ),

              if (_isDirectLoading)
                Container(
                  color: Colors.black54,
                  child: const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(color: Colors.pinkAccent),
                        SizedBox(height: 10),
                        Text(
                          "Đang mở luồng Karaoke siêu nét...",
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
                ),

              if (_directErrorMsg != null)
                Container(
                  color: Colors.black87,
                  padding: const EdgeInsets.all(16),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline,
                            color: Colors.redAccent, size: 40),
                        const SizedBox(height: 8),
                        Text(
                          _directErrorMsg!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 13),
                        ),
                        const SizedBox(height: 10),
                        if (_directQueue.isNotEmpty)
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.pinkAccent),
                            onPressed: _playNextDirect,
                            icon: const Icon(Icons.skip_next),
                            label: const Text("Qua bài tiếp theo"),
                          ),
                      ],
                    ),
                  ),
                ),

              // Nút chạm phóng Toàn màn hình (tự ẩn sau 5s, chạm khung video để hiện, nhấp đúp phóng to)
              if (_directCurrentSong != null && _showDirectStageHud)
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: InkWell(
                    onTap: _enterDirectFullscreen,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.65),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.white30),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.fullscreen, color: Colors.white, size: 18),
                          SizedBox(width: 4),
                          Text("Toàn màn hình",
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      ),
    );
  }

  /// Thanh tiện ích gọn dưới khung video (các nút Nối TV, Dừng/Phát, Qua bài đã đồng bộ chung ở thanh điều khiển trên cùng)
  Widget _buildDirectControlDeck({required bool isWide}) {
    final ctrl = _directController;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.07),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (ctrl != null && ctrl.value.isInitialized)
            ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: ctrl,
              builder: (context, val, _) {
                final durMs = val.duration.inMilliseconds;
                final posMs = val.position.inMilliseconds
                    .clamp(0, durMs > 0 ? durMs : 1);
                return Row(
                  children: [
                    Text(_formatDuration(val.position),
                        style: const TextStyle(
                            fontSize: 11, color: Colors.white70)),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6),
                          overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 12),
                        ),
                        child: Slider(
                          activeColor: Colors.pinkAccent,
                          inactiveColor: Colors.white24,
                          min: 0,
                          max: durMs > 0 ? durMs.toDouble() : 1.0,
                          value: posMs.toDouble(),
                          onChanged: durMs > 0
                              ? (v) => _seekDirectAndSyncTv(v.round())
                              : null,
                          onChangeEnd: durMs > 0
                              ? (v) => _seekDirectAndSyncTv(v.round(),
                                  syncImmediate: true)
                              : null,
                        ),
                      ),
                    ),
                    Text(_formatDuration(val.duration),
                        style: const TextStyle(
                            fontSize: 11, color: Colors.white70)),
                  ],
                );
              },
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap:
                    _directCurrentSong != null ? _replayDirectFromStart : null,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.replay,
                          color: _directCurrentSong != null
                              ? Colors.white
                              : Colors.white38,
                          size: 16),
                      const SizedBox(width: 3),
                      Text(
                        "Hát lại",
                        style: TextStyle(
                          color: _directCurrentSong != null
                              ? Colors.white
                              : Colors.white38,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: _toggleDirectMute,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                  decoration: BoxDecoration(
                    color: _isDirectMuted
                        ? Colors.orange.withOpacity(0.2)
                        : Colors.white10,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _isDirectMuted ? Icons.volume_off : Icons.volume_up,
                        color: _isDirectMuted
                            ? Colors.orangeAccent
                            : Colors.white70,
                        size: 15,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        _isDirectMuted ? "Tắt loa" : "Loa máy",
                        style: TextStyle(
                          color: _isDirectMuted
                              ? Colors.orangeAccent
                              : Colors.white70,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    tooltip: "Giảm âm lượng",
                    icon: const Icon(Icons.volume_down,
                        color: Colors.white, size: 21),
                    onPressed: () => _handleUnifiedVolume(-1),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 34, minHeight: 34),
                    tooltip: _isUnifiedPlaying ? "Tạm dừng" : "Phát tiếp",
                    icon: Icon(
                      _isUnifiedPlaying
                          ? Icons.pause_circle_filled
                          : Icons.play_circle_filled,
                      color: _isUnifiedPlaying
                          ? Colors.pinkAccent
                          : Colors.greenAccent,
                      size: 26,
                    ),
                    onPressed: _handleUnifiedPlayPause,
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    tooltip: "Qua bài",
                    icon: const Icon(Icons.skip_next,
                        color: Colors.white, size: 23),
                    onPressed: _handleUnifiedNext,
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    tooltip: "Tăng âm lượng",
                    icon: const Icon(Icons.volume_up,
                        color: Colors.white, size: 21),
                    onPressed: () => _handleUnifiedVolume(1),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDirectSubTabSwitcher() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _directSubTab = 0),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: _directSubTab == 0
                      ? Colors.pinkAccent
                      : Colors.white.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Text(
                  _isShowingSuggestions
                      ? "🔥 Đề xuất bài mới (${_searchResults.length})"
                      : "🔍 Chọn bài nhanh (${_searchResults.length})",
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _directSubTab = 1),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: _directSubTab == 1
                      ? Colors.pinkAccent
                      : Colors.white.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Text(
                  "🎵 Hàng chờ máy (${_directQueue.length})",
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDirectSongAndQueuePanel({VoidCallback? onActionInModal}) {
    if (_directSubTab == 1) {
      if (_directQueue.isEmpty) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.queue_music, color: Colors.white30, size: 42),
              const SizedBox(height: 8),
              const Text(
                "Hàng chờ Ca trực tiếp đang trống",
                style: TextStyle(color: Colors.white54, fontSize: 13),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () => setState(() => _directSubTab = 0),
                icon: const Icon(Icons.search, color: Colors.pinkAccent),
                label: const Text("Chọn bài hát ngay",
                    style: TextStyle(color: Colors.pinkAccent)),
              ),
            ],
          ),
        );
      }

      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  "Sắp hát tiếp (${_directQueue.length} bài)",
                  style: const TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 12,
                      fontWeight: FontWeight.bold),
                ),
                TextButton.icon(
                  onPressed: () {
                    final toDelete = List<Map<String, dynamic>>.from(_directQueue);
                    setState(() => _directQueue.clear());
                    for (final s in toDelete) {
                      _syncActionToTvIfConnected({
                        "action": "DELETE",
                        "song": {"id": s['id'], "title": s['title']},
                      });
                    }
                    _showSnack("🗑️ Đã xóa toàn bộ hàng chờ");
                  },
                  icon: const Icon(Icons.delete_sweep,
                      color: Colors.redAccent, size: 18),
                  label: const Text("Xóa hết",
                      style: TextStyle(color: Colors.redAccent, fontSize: 12)),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              itemCount: _directQueue.length,
              itemBuilder: (context, idx) {
                final song = _directQueue[idx];
                return Card(
                  color: Colors.white.withOpacity(0.08),
                  margin: const EdgeInsets.only(bottom: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  child: ListTile(
                    dense: true,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: SizedBox(
                        width: 72,
                        height: 42,
                        child: Image.network(
                          song['thumb']?.toString() ?? '',
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            color: Colors.black38,
                            child: const Icon(Icons.music_note,
                                color: Colors.white54, size: 20),
                          ),
                        ),
                      ),
                    ),
                    title: Text(
                      "${idx + 1}. ${song['title']}",
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: "Hát ngay",
                          icon: const Icon(Icons.play_circle_fill,
                              color: Colors.greenAccent, size: 24),
                          onPressed: () {
                            onActionInModal?.call();
                            final picked = _directQueue.removeAt(idx);
                            _playDirectNow(picked, jumpToTab: false);
                          },
                        ),
                        if (idx > 0)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: "Đưa lên đầu",
                            icon: const Icon(Icons.vertical_align_top,
                                color: Colors.amberAccent, size: 20),
                            onPressed: () {
                              setState(() {
                                final item = _directQueue.removeAt(idx);
                                _directQueue.insert(0, item);
                              });
                              _prewarmDirectSong(song['id']?.toString());
                              _syncActionToTvIfConnected(
                                  {"action": "PRIORITIZE", "song": song});
                            },
                          ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: "Xóa bài",
                          icon: const Icon(Icons.delete_outline,
                              color: Colors.redAccent, size: 20),
                          onPressed: () {
                            setState(() => _directQueue.removeAt(idx));
                            _syncActionToTvIfConnected({
                              "action": "DELETE",
                              "song": {
                                "id": song['id'],
                                "title": song['title']
                              },
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      );
    }

    if (_isSearching) {
      return const Center(
          child: CircularProgressIndicator(color: Colors.pinkAccent));
    }

    if (_searchResults.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text("Nhập tên bài hát trên thanh tìm kiếm để chọn bài",
                style: TextStyle(color: Colors.white54, fontSize: 13)),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => _loadSuggestedNewSongs(shuffleQueries: true),
              icon: const Icon(Icons.auto_awesome, color: Colors.amberAccent),
              label: const Text("Tải đề xuất bài mới",
                  style: TextStyle(color: Colors.amberAccent)),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        if (_isShowingSuggestions)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  "🔥 Đề xuất bài hát mới cho bạn",
                  style: TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold),
                ),
                InkWell(
                  onTap: () => _loadSuggestedNewSongs(shuffleQueries: true),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.refresh,
                            color: Colors.pinkAccent, size: 15),
                        SizedBox(width: 3),
                        Text("Đổi gợi ý",
                            style: TextStyle(
                                color: Colors.pinkAccent,
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            itemCount: _searchResults.length,
            itemBuilder: (context, idx) {
              final v = _searchResults[idx];
              final songMap = {
                'id': v.id.value,
                'title': v.title,
                'thumb': v.thumbnails.highResUrl,
              };
              final isPlayingThis = _directCurrentSong?['id'] == v.id.value;

              return Card(
                color: isPlayingThis
                    ? Colors.pinkAccent.withOpacity(0.22)
                    : Colors.white.withOpacity(0.07),
                margin: const EdgeInsets.only(bottom: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: isPlayingThis
                      ? const BorderSide(color: Colors.pinkAccent, width: 1.2)
                      : BorderSide.none,
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    onActionInModal?.call();
                    _playDirectNow(songMap, jumpToTab: false);
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: SizedBox(
                            width: 86,
                            height: 50,
                            child: Image.network(
                              songMap['thumb']!,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(
                                color: Colors.black38,
                                child: const Icon(Icons.music_video,
                                    color: Colors.white54),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                v.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    height: 1.2),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                v.author,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 10, color: Colors.white54),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: "Thêm vào hàng chờ",
                          icon: const Icon(Icons.playlist_add_circle,
                              color: Colors.amberAccent, size: 26),
                          onPressed: () => _addToDirectQueue(songMap),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: "Hát ngay",
                          icon: const Icon(Icons.play_circle_fill,
                              color: Colors.greenAccent, size: 28),
                          onPressed: () {
                            onActionInModal?.call();
                            _playDirectNow(songMap, jumpToTab: false);
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // CHẾ ĐỘ TOÀN MÀN HÌNH (FULLSCREEN KARAOKE TRÊN ĐIỆN THOẠI & TABLET)
  // ===========================================================================

  Widget _buildDirectFullscreenScaffold() {
    final ctrl = _directController;
    final bool isReady = ctrl != null && ctrl.value.isInitialized;
    final double safeAspect = (isReady &&
            ctrl.value.size.width > 0 &&
            ctrl.value.size.height > 0)
        ? ctrl.value.aspectRatio
        : (16 / 9);

    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          setState(() => _showFullscreenControls = !_showFullscreenControls);
          if (_showFullscreenControls) {
            _scheduleHideFullscreenHud();
            _revealDirectStageHud();
          }
        },
        onDoubleTap: _exitDirectFullscreen,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (isReady)
              Center(
                child: AspectRatio(
                  aspectRatio: safeAspect,
                  child: VideoPlayer(ctrl),
                ),
              ),

            if (_isDirectLoading)
              const Center(
                  child: CircularProgressIndicator(color: Colors.pinkAccent)),

            if (_directErrorMsg != null)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error, color: Colors.redAccent, size: 48),
                    const SizedBox(height: 8),
                    Text(_directErrorMsg!,
                        style: const TextStyle(color: Colors.white)),
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.pinkAccent),
                      onPressed: _playNextDirect,
                      icon: const Icon(Icons.skip_next),
                      label: const Text("Qua bài"),
                    ),
                  ],
                ),
              ),

            // Dòng chữ chạy Karaoke luôn nổi phía trên cùng
            if (_directCurrentSong != null && !_showFullscreenControls)
              Positioned(
                top: 6,
                left: 16,
                right: 16,
                child: SizedBox(
                  height: 26,
                  child: Marquee(
                    text: _directMarqueeText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      shadows: [
                        Shadow(
                            offset: Offset(2, 2),
                            blurRadius: 3,
                            color: Colors.black),
                        Shadow(
                            offset: Offset(-1, -1),
                            blurRadius: 2,
                            color: Colors.black),
                      ],
                    ),
                    velocity: 42,
                    blankSpace: 120,
                  ),
                ),
              ),

            // Bảng điều khiển nổi khi chạm màn hình
            if (_showFullscreenControls) ...[
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Colors.black87, Colors.transparent],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back,
                              color: Colors.white),
                          onPressed: _exitDirectFullscreen,
                        ),
                        Expanded(
                          child: Text(
                            _directCurrentSong?['title']?.toString() ??
                                "Ca trực tiếp",
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.amberAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: _toggleDirectResolution,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.purple,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: Colors.amberAccent),
                            ),
                            child: Text(
                              _directMaxResolution >= 1080
                                  ? "Full HD 1080p"
                                  : "HD 720p",
                              style: const TextStyle(
                                color: Colors.amberAccent,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.pinkAccent,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                            ),
                          ),
                          onPressed: _openFullscreenSongPickerSheet,
                          icon: const Icon(Icons.queue_music, size: 18),
                          label: Text("Chọn bài (${_directQueue.length})"),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Colors.transparent, Colors.black87],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isReady)
                          ValueListenableBuilder<VideoPlayerValue>(
                            valueListenable: ctrl,
                            builder: (context, val, _) {
                              final durMs = val.duration.inMilliseconds;
                              final posMs = val.position.inMilliseconds
                                  .clamp(0, durMs > 0 ? durMs : 1);
                              return Row(
                                children: [
                                  Text(_formatDuration(val.position),
                                      style: const TextStyle(
                                          color: Colors.white, fontSize: 12)),
                                  Expanded(
                                    child: Slider(
                                      activeColor: Colors.pinkAccent,
                                      inactiveColor: Colors.white30,
                                      min: 0,
                                      max: durMs > 0 ? durMs.toDouble() : 1.0,
                                      value: posMs.toDouble(),
                                      onChanged: durMs > 0
                                          ? (v) {
                                              _scheduleHideFullscreenHud();
                                              _revealDirectStageHud();
                                              _seekDirectAndSyncTv(v.round());
                                            }
                                          : null,
                                      onChangeEnd: durMs > 0
                                          ? (v) => _seekDirectAndSyncTv(
                                              v.round(),
                                              syncImmediate: true)
                                          : null,
                                    ),
                                  ),
                                  Text(_formatDuration(val.duration),
                                      style: const TextStyle(
                                          color: Colors.white, fontSize: 12)),
                                ],
                              );
                            },
                          ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.replay,
                                      color: Colors.white),
                                  onPressed: () {
                                    _scheduleHideFullscreenHud();
      _revealDirectStageHud();
                                    _replayDirectFromStart();
                                  },
                                ),
                                IconButton(
                                  icon: Icon(
                                    ctrl?.value.isPlaying == true
                                        ? Icons.pause_circle_filled
                                        : Icons.play_circle_filled,
                                    color: Colors.pinkAccent,
                                    size: 36,
                                  ),
                                  onPressed: _handleUnifiedPlayPause,
                                ),
                                IconButton(
                                  icon: const Icon(Icons.skip_next,
                                      color: Colors.white, size: 28),
                                  onPressed: () {
                                    _scheduleHideFullscreenHud();
      _revealDirectStageHud();
                                    _handleUnifiedNext();
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(Icons.volume_down,
                                      color: Colors.white),
                                  onPressed: () => _handleUnifiedVolume(-1),
                                ),
                                IconButton(
                                  icon: Icon(
                                    _isDirectVocalOff
                                        ? Icons.voice_over_off
                                        : Icons.record_voice_over,
                                    color: _isDirectVocalOff
                                        ? Colors.cyanAccent
                                        : Colors.white70,
                                  ),
                                  onPressed: () {
                                    _scheduleHideFullscreenHud();
      _revealDirectStageHud();
                                    _setDirectVocalOff(!_isDirectVocalOff);
                                  },
                                ),
                                IconButton(
                                  icon: Icon(
                                    _isDirectMuted
                                        ? Icons.volume_off
                                        : Icons.volume_mute,
                                    color: _isDirectMuted
                                        ? Colors.orangeAccent
                                        : Colors.white70,
                                  ),
                                  onPressed: () {
                                    _scheduleHideFullscreenHud();
      _revealDirectStageHud();
                                    _toggleDirectMute();
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(Icons.volume_up,
                                      color: Colors.white),
                                  onPressed: () => _handleUnifiedVolume(1),
                                ),
                              ],
                            ),
                            if (_directQueue.isNotEmpty)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12),
                                  child: Text(
                                    "⏭ Bài tiếp: ${_directQueue.first['title']}",
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        color: Colors.white70, fontSize: 12),
                                  ),
                                ),
                              ),
                            TextButton.icon(
                              onPressed: _exitDirectFullscreen,
                              icon: const Icon(Icons.fullscreen_exit,
                                  color: Colors.white),
                              label: const Text("Thu nhỏ",
                                  style: TextStyle(color: Colors.white)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _openFullscreenSongPickerSheet() {
    _directStageHudTimer?.cancel();
    _fullscreenHudTimer?.cancel();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xEE1A0033),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return FractionallySizedBox(
              heightFactor: 0.85,
              child: Padding(
                padding: EdgeInsets.only(
                  top: 12,
                  bottom: MediaQuery.of(ctx).viewInsets.bottom,
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 15),
                      child: Row(
                        children: [
                          Expanded(
                            child: Container(
                              height: 38,
                              decoration: BoxDecoration(
                                color: Colors.white.withOpacity(0.15),
                                borderRadius: BorderRadius.circular(19),
                              ),
                              child: TextField(
                                controller: _searchController,
                                textAlignVertical: TextAlignVertical.center,
                                textInputAction: TextInputAction.search,
                                onSubmitted: (q) async {
                                  await _searchYouTube(q, keepCurrentTab: true);
                                  if (ctx.mounted) setSheetState(() {});
                                },
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 13),
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText:
                                      "Tìm bài mới trong lúc đang hát...",
                                  hintStyle: const TextStyle(
                                      color: Colors.white54, fontSize: 12.5),
                                  border: InputBorder.none,
                                  prefixIcon: const Icon(Icons.search,
                                      color: Colors.white70, size: 19),
                                  suffixIcon: IconButton(
                                    icon: const Icon(Icons.send,
                                        color: Colors.pinkAccent, size: 18),
                                    onPressed: () async {
                                      await _searchYouTube(
                                          _searchController.text,
                                          keepCurrentTab: true);
                                      if (ctx.mounted) setSheetState(() {});
                                    },
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.white),
                            onPressed: () => Navigator.pop(sheetCtx),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 15),
                      child: Row(
                        children: [
                          ChoiceChip(
                            label:
                                Text("Kết quả (${_searchResults.length})"),
                            selected: _directSubTab == 0,
                            selectedColor: Colors.pinkAccent,
                            onSelected: (_) {
                              setState(() => _directSubTab = 0);
                              setSheetState(() {});
                            },
                          ),
                          const SizedBox(width: 10),
                          ChoiceChip(
                            label: Text(
                                "Hàng chờ máy (${_directQueue.length})"),
                            selected: _directSubTab == 1,
                            selectedColor: Colors.pinkAccent,
                            onSelected: (_) {
                              setState(() => _directSubTab = 1);
                              setSheetState(() {});
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Expanded(
                      child: _buildDirectSongAndQueuePanel(
                        onActionInModal: () => Navigator.pop(sheetCtx),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(_scheduleHideFullscreenHud);
  }

  Widget _buildDirectMiniPlayerBar() {
    final ctrl = _directController;
    return InkWell(
      onTap: () => setState(() => _isDirectSingingMode = true),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF2D124D),
          border: Border(
            top: BorderSide(color: Colors.pinkAccent.withOpacity(0.6)),
          ),
        ),
        child: Row(
          children: [
            const Icon(Icons.mic_external_on,
                color: Colors.pinkAccent, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    "Đang ca trực tiếp trên máy (Chạm để mở)",
                    style: TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 10,
                        fontWeight: FontWeight.bold),
                  ),
                  Text(
                    _directCurrentSong?['title']?.toString() ??
                        "Đang tải bài hát...",
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                ctrl?.value.isPlaying == true
                    ? Icons.pause_circle_filled
                    : Icons.play_circle_filled,
                color: Colors.pinkAccent,
                size: 28,
              ),
              onPressed: _handleUnifiedPlayPause,
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.skip_next, color: Colors.white),
              onPressed: _handleUnifiedNext,
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, color: Colors.white54, size: 20),
              onPressed: _stopDirectPlayer,
            ),
          ],
        ),
      ),
    );
  }

  // ===========================================================================
  // CÁC TAB BÀI HÁT, KÊNH & HÀNG ĐỢI TIVI
  // ===========================================================================

  Widget _buildChannelsTab() {
    const singers = [
      "Lệ Quyên",
      "Quang Lê",
      "Mạnh Quỳnh",
      "Phi Nhung",
      "Đan Trường",
      "Cẩm Ly",
      "Trường Vũ",
      "Như Quỳnh",
      "Mỹ Tâm",
      "Quang Dũng",
      "Đàm Vĩnh Hưng",
      "Dương Ngọc Thái",
      "Sơn Tùng M-TP",
      "Hòa Minzy",
      "Phan Mạnh Quỳnh",
      "Bùi Anh Tuấn",
      "Hồ Ngọc Hà",
      "Trịnh Công Sơn",
    ];
    final screenWidth = MediaQuery.of(context).size.width;
    int cols = 3;
    if (screenWidth > 900) {
      cols = 5;
    } else if (screenWidth > 600) {
      cols = 4;
    }

    return GridView.builder(
      padding: const EdgeInsets.all(14),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        childAspectRatio: 0.85,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
      ),
      itemCount: singers.length,
      itemBuilder: (context, index) {
        final name = singers[index];
        final avatarUrl = _singerAvatarCache[name] ?? '';
        if (avatarUrl.isEmpty && !_singerAvatarLoading.contains(name)) {
          Future.microtask(() => _prefetchSingerAvatar(name));
        }
        return InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            FocusManager.instance.primaryFocus?.unfocus();
            setState(() => _currentIndex = 0);
            _searchYouTube(_isKaraokeMode ? "$name karaoke" : name);
          },
          child: Column(
            children: [
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: Colors.amberAccent.withOpacity(0.65), width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.purpleAccent.withOpacity(0.35),
                        blurRadius: 12,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                  child: ClipOval(
                    child: avatarUrl.isNotEmpty
                        ? Image.network(
                            avatarUrl,
                            fit: BoxFit.cover,
                            width: double.infinity,
                            height: double.infinity,
                            errorBuilder: (_, __, ___) => const CircleAvatar(
                              backgroundColor: Color(0xFF2D1B5E),
                              child: Icon(Icons.person,
                                  color: Colors.amberAccent, size: 36),
                            ),
                          )
                        : const CircleAvatar(
                            backgroundColor: Color(0xFF2D1B5E),
                            child: Icon(Icons.person,
                                color: Colors.amberAccent, size: 36),
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                name,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMainContent() {
    if (_currentIndex == 2) return _buildChannelsTab();

    if (_isSearching) {
      return const Center(
          child: CircularProgressIndicator(color: Colors.purpleAccent));
    }

    bool isQueueTab = _currentIndex == 1;
    List<dynamic> listToDisplay = isQueueTab ? _queue : _searchResults;

    if (isQueueTab && listToDisplay.isEmpty && _currentSong == null) {
      return const Center(
          child: Text("Hàng đợi Tivi đang trống",
              style: TextStyle(color: Colors.white54)));
    }

    double screenWidth = MediaQuery.of(context).size.width;
    int crossAxisCount = 2;
    if (screenWidth > 900) {
      crossAxisCount = 4;
    } else if (screenWidth > 600) {
      crossAxisCount = 3;
    }

    return Stack(
      children: [
        Column(
          children: [
            if (isQueueTab && _currentSong != null)
              Container(
                margin: const EdgeInsets.fromLTRB(15, 10, 15, 0),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.green.withOpacity(0.18),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.greenAccent.withOpacity(0.6)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.tv, color: Colors.greenAccent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        "Đang phát trên Tivi: ${_currentSong!['title'] ?? ''}",
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.greenAccent,
                            fontWeight: FontWeight.bold,
                            fontSize: 12),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => _sendCommandToTv({"action": "NEXT"}),
                      icon: const Icon(Icons.skip_next,
                          color: Colors.white, size: 18),
                      label: const Text("Qua bài",
                          style: TextStyle(color: Colors.white, fontSize: 12)),
                    ),
                  ],
                ),
              ),
            if (!isQueueTab && _isShowingSuggestions && listToDisplay.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(15, 4, 15, 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      "🔥 Đề xuất bài hát mới cho bạn",
                      style: TextStyle(
                        color: Colors.amberAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    InkWell(
                      onTap: () => _loadSuggestedNewSongs(shuffleQueries: true),
                      child: const Padding(
                        padding:
                            EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.refresh,
                                color: Colors.purpleAccent, size: 15),
                            SizedBox(width: 4),
                            Text(
                              "Đổi gợi ý",
                              style: TextStyle(
                                color: Colors.purpleAccent,
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: isQueueTab && listToDisplay.isEmpty
                  ? const Center(
                      child: Text("Chưa có bài hát tiếp theo trong hàng đợi Tivi",
                          style: TextStyle(color: Colors.white54)))
                  : GridView.builder(
                      padding: const EdgeInsets.all(15),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        childAspectRatio: 1.1,
                        crossAxisSpacing: 15,
                        mainAxisSpacing: 15,
                      ),
                      itemCount: listToDisplay.length,
                      itemBuilder: (context, i) {
                        final item = listToDisplay[i];
                        String id =
                            isQueueTab ? item['id'] : (item as Video).id.value;
                        String title =
                            isQueueTab ? item['title'] : (item as Video).title;
                        String thumb = isQueueTab
                            ? (item['thumb']?.toString() ?? '')
                            : (item as Video).thumbnails.highResUrl;
                        String author =
                            isQueueTab ? "" : (item as Video).author;
                        final songMap = {
                          'id': id,
                          'title': title,
                          'thumb': thumb
                        };

                        return InkWell(
                          onTap: () {
                            if (isQueueTab) {
                              _showSongMenu(songMap, isQueueTab: true);
                            } else {
                              _addToTvQueue(songMap);
                            }
                          },
                          child: Container(
                            decoration: BoxDecoration(
                              color: isQueueTab
                                  ? Colors.red.withOpacity(0.1)
                                  : Colors.white.withOpacity(0.05),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                AspectRatio(
                                  aspectRatio: 16 / 9,
                                  child: ClipRRect(
                                    borderRadius: const BorderRadius.vertical(
                                        top: Radius.circular(10)),
                                    child: Image.network(
                                      thumb,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Container(
                                        color: Colors.black38,
                                        child: const Center(
                                            child: Icon(Icons.music_video,
                                                color: Colors.white54)),
                                      ),
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8.0, vertical: 4.0),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.bold,
                                                height: 1.2)),
                                        if (!isQueueTab &&
                                            author.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(author,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                  fontSize: 10,
                                                  color: Colors.white54)),
                                        ]
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
        if (_isProcessing)
          Container(
              color: Colors.black54,
              child: const Center(
                  child: CircularProgressIndicator(color: Colors.purple))),
      ],
    );
  }

  void _showSongMenu(Map<String, dynamic> song, {required bool isQueueTab}) {
    FocusManager.instance.primaryFocus?.unfocus();

    if (isQueueTab) {
      showDialog(
        context: context,
        builder: (dlgCtx) => Dialog(
          backgroundColor: const Color(0xFF1E1336),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: Colors.amberAccent.withOpacity(0.5)),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    song['title'] ?? '',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 20),
                    label: const Text("Phát ngay",
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    onPressed: () {
                      Navigator.pop(dlgCtx);
                      _playNowOnTv(song);
                    },
                  ),
                  const SizedBox(height: 8),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber.shade800,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: const Icon(Icons.vertical_align_top_rounded, size: 20),
                    label: const Text("Lên đầu",
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    onPressed: () {
                      Navigator.pop(dlgCtx);
                      _prioritizeOnTv(song);
                    },
                  ),
                  const SizedBox(height: 8),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red.shade700,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: const Icon(Icons.delete_outline_rounded, size: 20),
                    label: const Text("Xóa",
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    onPressed: () {
                      Navigator.pop(dlgCtx);
                      _deleteFromTvQueue(song);
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF2D1B4E),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(15, 14, 15, 8),
                child: Text(
                  song['title'],
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                      color: Colors.white),
                ),
              ),
              const Divider(color: Colors.white24, height: 1),
              Padding(
                padding: const EdgeInsets.only(top: 8, left: 16, bottom: 2),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _isConnected
                        ? "📺 ĐIỀU KHIỂN TIVI BAOKARA"
                        : "📺 ĐIỀU KHIỂN TIVI BAOKARA (Chưa kết nối)",
                    style: TextStyle(
                        color:
                            _isConnected ? Colors.greenAccent : Colors.white60,
                        fontSize: 11,
                        fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              ListTile(
                dense: true,
                leading:
                    const Icon(Icons.play_circle, color: Colors.greenAccent),
                title: const Text("Hát ngay"),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _playNowOnTv(song);
                },
              ),
              if (!isQueueTab)
                ListTile(
                  dense: true,
                  leading:
                      const Icon(Icons.playlist_add, color: Colors.blueAccent),
                  title: const Text("Thêm vào danh sách Tivi"),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _addToTvQueue(song);
                  },
                ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.priority_high, color: Colors.amber),
                title: const Text("Lên đầu"),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _prioritizeOnTv(song);
                },
              ),
              if (isQueueTab)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.delete, color: Colors.redAccent),
                  title: const Text("Xóa"),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _deleteFromTvQueue(song);
                  },
                ),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );
  }

  void _showConnectionMenu() {
    FocusManager.instance.primaryFocus?.unfocus();
    showDialog(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: const Color(0xFF1E1336),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.purpleAccent.withOpacity(0.4)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 300),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text(
                    "Kết Nối Tivi",
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                      color: Colors.amberAccent,
                    ),
                  ),
                ),
                const Divider(color: Colors.white12, height: 1),
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: const Icon(Icons.radar,
                      color: Colors.blueAccent, size: 22),
                  title: const Text("Dò Tivi tự động",
                      style: TextStyle(fontSize: 14, color: Colors.white)),
                  onTap: () {
                    Navigator.pop(context);
                    _autoScanNetwork();
                  },
                ),
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: const Icon(Icons.qr_code_scanner,
                      color: Colors.greenAccent, size: 22),
                  title: const Text("Quét mã QR",
                      style: TextStyle(fontSize: 14, color: Colors.white)),
                  onTap: () async {
                    Navigator.pop(context);
                    final scannedIp = await Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const QRScannerScreen()));
                    if (scannedIp != null &&
                        scannedIp is String &&
                        scannedIp.isNotEmpty) {
                      _connectToIp(scannedIp);
                    }
                  },
                ),
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: const Icon(Icons.keyboard,
                      color: Colors.orangeAccent, size: 22),
                  title: const Text("Nhập IP thủ công",
                      style: TextStyle(fontSize: 14, color: Colors.white)),
                  onTap: () {
                    Navigator.pop(context);
                    _showIpManualDialog();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showIpManualDialog() {
    final c = TextEditingController(text: _currentIp);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF2D1B4E),
        title:
            const Text("Nhập IP Tivi", style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: c,
          style: const TextStyle(color: Colors.white),
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: "VD: 192.168.1.5"),
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.purple),
            onPressed: () {
              Navigator.pop(context);
              _connectToIp(c.text.trim());
            },
            child:
                const Text("Kết nối", style: TextStyle(color: Colors.white)),
          )
        ],
      ),
    );
  }

  // ===========================================================================
  // TAB 4: CÀI ĐẶT APP BAOKARA TRÊN TV (ĐỒNG BỘ 2 CHIỀU QUA WEBSOCKET)
  // ===========================================================================

  Future<void> _showRemoteGreetingEditorDialog() async {
    final ctrl = TextEditingController(text: _tvGreetingText);
    const presets = [
      "CHÀO MỪNG QUÝ KHÁCH ĐẾN VỚI KARAOKE BAOKARA - CHÚC QUÝ KHÁCH CA HÁT VUI VẺ!",
      "CHÚC MỪNG SINH NHẬT VUI VẺ - CHÚC BẠN HÁT HAY NHƯ CA SĨ!",
      "GIA ĐÌNH SUM VẦY - CA HÁT HẾT MÌNH CÙNG KARAOKE BAOKARA!",
      "KÍNH CHÚC QUÝ KHÁCH MỘT BUỔI TỐI THƯ GIÃN VÀ TRÀN ĐẦY NIỀM VUI!",
    ];

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1033),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.amberAccent, width: 1.3),
        ),
        title: const Row(
          children: [
            Icon(Icons.campaign_rounded, color: Colors.amberAccent),
            SizedBox(width: 8),
            Text(
              "Sửa Lời Chào Trên TV",
              style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold),
            ),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: ctrl,
                  maxLines: 3,
                  minLines: 2,
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: "Nhập lời chào (để trống để tắt)...",
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: Colors.black38,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  "Chọn nhanh mẫu lời chào:",
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
                const SizedBox(height: 6),
                ...presets.map(
                  (sample) => Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => ctrl.text = sample,
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.07),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          sample,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 11.5),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => ctrl.clear(),
            child: const Text("Xóa trống",
                style: TextStyle(color: Colors.redAccent)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Hủy", style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
            onPressed: () {
              final nextText = ctrl.text.trim();
              setState(() => _tvGreetingText = nextText);
              _pushTvSettingsUpdate({'greetingText': nextText});
              Navigator.pop(ctx);
              _showSnack("✅ Đã gửi lời chào mới lên TV!", color: Colors.green);
            },
            child: const Text("Lưu lên TV",
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    ctrl.dispose();
  }

  Future<void> _pickRemoteWallpaperFromDevice() async {
    if (!_isConnected || _currentIp.isEmpty) {
      _showSnack("⚠️ Vui lòng kết nối TV trước khi gửi ảnh/video!",
          color: Colors.orange);
      return;
    }
    try {
      final res = await platform.invokeMethod('pickDirectIdleMedia');
      if (res is! Map) return;
      final type = res['type']?.toString() ?? 'image';
      final path = res['path']?.toString() ?? '';
      if (path.isEmpty) return;
      final file = File(path);
      if (!file.existsSync()) return;

      final bool isVideo = type == 'video';
      _showSnack(
        isVideo
            ? "⏳ Đang gửi video màn hình chờ lên TV..."
            : "⏳ Đang gửi ảnh màn hình chờ lên TV...",
        color: Colors.lightBlueAccent,
      );

      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 8);
      final req = await client.post(_currentIp, 8989, '/upload_wallpaper');
      req.headers.set('x-media-type', isVideo ? 'video' : 'image');
      req.contentLength = await file.length();
      await req.addStream(file.openRead());
      final resp = await req.close();
      await resp.drain();
      client.close();

      if (!mounted) return;
      if (resp.statusCode == 200) {
        setState(() {
          _tvWallpaperMode = isVideo ? 'video_file' : 'file';
        });
        _showSnack(
          isVideo
              ? "✅ Đã gửi video màn hình chờ lên TV!"
              : "✅ Đã gửi ảnh màn hình chờ lên TV!",
          color: Colors.green,
        );
      } else {
        _showSnack("❌ TV không nhận được tệp (${resp.statusCode})!",
            color: Colors.redAccent);
      }
    } catch (e) {
      _showSnack("❌ Không gửi được ảnh/video lên TV!", color: Colors.redAccent);
    }
  }

  Future<void> _showRemoteWallpaperUrlDialog() async {
    final ctrl = TextEditingController(
      text: _tvWallpaperMode == 'url' ? _tvWallpaperCustomValue : '',
    );
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1033),
        title: const Text(
          "Link Ảnh Nền Cho TV",
          style: TextStyle(color: Colors.amberAccent, fontSize: 16),
        ),
        content: TextField(
          controller: ctrl,
          style: const TextStyle(color: Colors.white, fontSize: 13),
          decoration: const InputDecoration(
            hintText: "https://example.com/anh-nen.jpg",
            hintStyle: TextStyle(color: Colors.white38),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Hủy", style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.purple),
            onPressed: () {
              final url = ctrl.text.trim();
              if (!url.startsWith('http')) {
                _showSnack("❌ Link ảnh phải bắt đầu bằng http:// hoặc https://",
                    color: Colors.orange);
                return;
              }
              setState(() {
                _tvWallpaperMode = 'url';
                _tvWallpaperCustomValue = url;
              });
              _pushTvSettingsUpdate({
                'wallpaperMode': 'url',
                'wallpaperCustomValue': url,
              });
              Navigator.pop(ctx);
            },
            child: const Text("Áp dụng lên TV",
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    ctrl.dispose();
  }

  bool _isCheckingRemoteUpdate = false;

  Future<void> _checkRemoteForUpdate() async {
    if (_isCheckingRemoteUpdate) return;
    setState(() => _isCheckingRemoteUpdate = true);
    _showSnack("⏳ Đang kiểm tra phiên bản mới...", color: Colors.blueAccent);

    const String currentVersion = "1.0.0";
    const int currentBuild = 1;
    const String releasePageUrl =
        "https://github.com/anhbaotv/Baokara/releases/tag/Baokara";
    bool hasNewVersion = false;
    String latestVersion = currentVersion;
    String releaseNotes = "Bạn đang sử dụng phiên bản mới nhất.";
    String apkUrl = releasePageUrl;

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      // 0. Kiểm tra OTA đẩy từ Baokara Admin
      final String otaKey = kIsDirectOnlyFlavor
          ? 'baokara_mobile'
          : (kIsTvOnlyFlavor ? 'baokara_remote' : 'baokara_pro');
      try {
        final fbUri = Uri.parse(
            "https://baokaraadmin-default-rtdb.asia-southeast1.firebasedatabase.app/global_config/ota/$otaKey.json");
        final fbReq = await client.getUrl(fbUri).timeout(const Duration(seconds: 5));
        final fbResp = await fbReq.close().timeout(const Duration(seconds: 5));
        if (fbResp.statusCode == 200) {
          final fbBody = await utf8.decoder.bind(fbResp).join();
          if (fbBody.trim() != 'null') {
            final fbData = jsonDecode(fbBody);
            if (fbData is Map) {
              final int b = int.tryParse(fbData['buildNumber']?.toString() ?? '0') ?? 0;
              final String v = fbData['version']?.toString().trim() ?? currentVersion;
              final String u = fbData['apkUrl']?.toString().trim() ?? '';
              final String n = fbData['releaseNotes']?.toString().trim() ?? '';
              if (b > currentBuild && u.startsWith('http')) {
                hasNewVersion = true;
                latestVersion = v;
                apkUrl = u;
                if (n.isNotEmpty) releaseNotes = n;
              }
            }
          }
        }
      } catch (_) {}

      // 1. Kiểm tra trực tiếp từ GitHub Release tag Baokara (ẩn link)
      if (!hasNewVersion) {
      final ghUri = Uri.parse(
          "https://api.github.com/repos/anhbaotv/Baokara/releases/tags/Baokara");
      final ghReq = await client.getUrl(ghUri).timeout(const Duration(seconds: 6));
      ghReq.headers.set('User-Agent', 'Baokara-OTA');
      ghReq.headers.set('Accept', 'application/vnd.github+json');
      final ghResp = await ghReq.close().timeout(const Duration(seconds: 6));
      if (ghResp.statusCode == 200) {
        final ghBody = await utf8.decoder.bind(ghResp).join();
        final ghData = jsonDecode(ghBody);
        if (ghData is Map) {
          final assets = ghData['assets'];
          if (assets is List) {
            for (final a in assets) {
              if (a is! Map) continue;
              final name = (a['name']?.toString() ?? '').toLowerCase();
              final dl = a['browser_download_url']?.toString().trim() ?? '';
              if (name == 'update_remote.json' && dl.startsWith('http')) {
                final jReq = await client.getUrl(Uri.parse(dl)).timeout(const Duration(seconds: 6));
                final jResp = await jReq.close().timeout(const Duration(seconds: 6));
                if (jResp.statusCode == 200) {
                  final jData = jsonDecode(await utf8.decoder.bind(jResp).join());
                  if (jData is Map) {
                    final int b = int.tryParse(jData['buildNumber']?.toString() ?? '0') ?? 0;
                    final String v = jData['version']?.toString().trim() ?? currentVersion;
                    final String u = jData['apkUrl']?.toString().trim() ?? '';
                    final String n = jData['releaseNotes']?.toString().trim() ?? '';
                    if (b > currentBuild && u.startsWith('http')) {
                      hasNewVersion = true;
                      latestVersion = v;
                      apkUrl = u;
                      if (n.isNotEmpty) releaseNotes = n;
                    }
                  }
                }
              } else if (name.endsWith('.apk') && dl.startsWith('http')) {
                final bool matchesFlavor = kIsDirectOnlyFlavor
                    ? (name.contains('mobile') || name.contains('direct'))
                    : (kIsTvOnlyFlavor
                        ? (name.contains('remote') && !name.contains('pro'))
                        : (name.contains('pro') || name.contains('all')));
                if (matchesFlavor) {
                  apkUrl = dl;
                  hasNewVersion = true;
                  final bodyTxt = ghData['body']?.toString() ?? '';
                  if (bodyTxt.trim().isNotEmpty) releaseNotes = bodyTxt.trim();
                }
              }
            }
          }
        }
      }
      }

      if (!hasNewVersion) {
        final ts = DateTime.now().millisecondsSinceEpoch;
        final uri = Uri.parse(
            "https://raw.githubusercontent.com/anhbaotv/Baokara/main/update_remote.json?t=$ts");
        final req = await client.getUrl(uri).timeout(const Duration(seconds: 6));
        final resp = await req.close().timeout(const Duration(seconds: 6));
        if (resp.statusCode == 200) {
          final body = await utf8.decoder.bind(resp).join();
          final data = jsonDecode(body);
          if (data is Map) {
            final int b = int.tryParse(data['buildNumber']?.toString() ?? '0') ?? 0;
            final String v = data['version']?.toString().trim() ?? currentVersion;
            final String url = data['apkUrl']?.toString().trim() ?? "";
            final String notes = data['releaseNotes']?.toString().trim() ?? "";
            if (b > currentBuild && url.startsWith('http')) {
              hasNewVersion = true;
              latestVersion = v;
              apkUrl = url;
              if (notes.isNotEmpty) releaseNotes = notes;
            }
          }
        }
      }
    } catch (_) {
    } finally {
      try {
        client.close(force: true);
      } catch (_) {}
      if (mounted) setState(() => _isCheckingRemoteUpdate = false);
    }

    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1F103A),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: hasNewVersion ? Colors.greenAccent : Colors.amberAccent,
            width: 1.4,
          ),
        ),
        title: Row(
          children: [
            Icon(
              hasNewVersion ? Icons.system_update : Icons.verified_rounded,
              color: hasNewVersion ? Colors.greenAccent : Colors.amberAccent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                hasNewVersion
                    ? "CÓ BẢN CẬP NHẬT MỚI ($latestVersion)"
                    : "KIỂM TRA CẬP NHẬT",
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Text(
          hasNewVersion
              ? "Phiên bản hiện tại: v$currentVersion\nPhiên bản mới: v$latestVersion\n\n$releaseNotes"
              : "Ứng dụng đang ở phiên bản mới nhất (v$currentVersion).",
          style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.4),
        ),
        actions: [
          if (hasNewVersion && apkUrl.isNotEmpty)
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: apkUrl));
                Navigator.pop(ctx);
                _showSnack("📋 Đã sao chép link tải bản mới (dán vào trình duyệt để tải)!",
                    color: Colors.green);
              },
              child: const Text("Tải bản cập nhật",
                  style: TextStyle(color: Colors.greenAccent)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Đóng",
                style: TextStyle(color: Colors.amberAccent)),
          ),
        ],
      ),
    );
  }

  Widget _buildRemoteSettingPill({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    Color activeColor = Colors.amberAccent,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? activeColor.withOpacity(0.22)
              : Colors.white.withOpacity(0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? activeColor : Colors.white12,
            width: selected ? 1.4 : 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? activeColor : Colors.white70,
            fontSize: 12,
            fontWeight: selected ? FontWeight.bold : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  String _remotePinDraft = "";
  String? _remotePinError;

  Future<void> _setRemoteThemeIndex(int index) async {
    final safe = index.clamp(0, _remoteThemes.length - 1);
    setState(() => _remoteThemeIndex = safe);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('remote_theme_index', safe);
  }

  void _showChangeRemotePasswordDialog() {
    final ctrl = TextEditingController();
    String? err;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: const Color(0xFF1F103A),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Colors.cyanAccent, width: 1.2),
          ),
          title: const Text(
            "Đổi mật khẩu Cài đặt",
            style: TextStyle(
                color: Colors.cyanAccent,
                fontSize: 16,
                fontWeight: FontWeight.bold),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                keyboardType: TextInputType.number,
                maxLength: 8,
                obscureText: true,
                style: const TextStyle(color: Colors.white, fontSize: 16),
                decoration: InputDecoration(
                  hintText: "Nhập mật khẩu mới (4–8 số)",
                  hintStyle:
                      const TextStyle(color: Colors.white54, fontSize: 13),
                  errorText: err,
                  filled: true,
                  fillColor: Colors.white10,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text("Hủy", style: TextStyle(color: Colors.white70)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.cyanAccent,
                foregroundColor: Colors.black,
              ),
              onPressed: () async {
                final val = ctrl.text.trim();
                if (val.length < 4) {
                  setDlg(() => err = "Tối thiểu 4 chữ số");
                  return;
                }
                final prefs = await SharedPreferences.getInstance();
                await prefs.setString('remote_settings_password', val);
                if (mounted) {
                  setState(() => _remoteSettingsPassword = val);
                }
                if (ctx.mounted) Navigator.pop(ctx);
                _showSnack("🔐 Đã đổi mật khẩu Cài đặt!", color: Colors.green);
              },
              child: const Text("Lưu",
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  int _remoteSettingsTab = 0;

  Widget _buildTvSettingsTab() {
    if (_isRemoteSettingsLockedByAdmin) {
      return Center(
        child: Container(
          width: 320,
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.08),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.redAccent.withOpacity(0.7)),
          ),
          child: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_person_rounded,
                  color: Colors.redAccent, size: 42),
              SizedBox(height: 10),
              Text(
                "PHẦN CÀI ĐẶT ĐÃ BỊ KHÓA",
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: 6),
              Text(
                "Quản trị viên đã khóa quyền truy cập Cài đặt trên thiết bị này.",
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ],
          ),
        ),
      );
    }
    if (!_isRemoteSettingsUnlocked) {
      return Center(
        child: Container(
          width: 320,
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.08),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.amberAccent.withOpacity(0.7)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_rounded,
                  color: Colors.amberAccent, size: 36),
              const SizedBox(height: 8),
              const Text(
                "NHẬP MẬT KHẨU CÀI ĐẶT",
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                "Mật khẩu mặc định: 0000",
                style: TextStyle(color: Colors.white54, fontSize: 11.5),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.black38,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white24),
                ),
                child: Text(
                  _remotePinDraft.isEmpty
                      ? "• • • •"
                      : List.filled(_remotePinDraft.length, "●").join(" "),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.amberAccent,
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 4,
                  ),
                ),
              ),
              if (_remotePinError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _remotePinError!,
                  style:
                      const TextStyle(color: Colors.redAccent, fontSize: 12),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  for (final d in [
                    '1',
                    '2',
                    '3',
                    '4',
                    '5',
                    '6',
                    '7',
                    '8',
                    '9',
                    'Xóa',
                    '0',
                    'Mở'
                  ])
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        if (d == 'Xóa') {
                          if (_remotePinDraft.isNotEmpty) {
                            setState(() {
                              _remotePinDraft = _remotePinDraft.substring(
                                  0, _remotePinDraft.length - 1);
                              _remotePinError = null;
                            });
                          }
                        } else if (d == 'Mở') {
                          if (_remotePinDraft == _remoteSettingsPassword) {
                            setState(() {
                              _isRemoteSettingsUnlocked = true;
                              _remotePinDraft = "";
                              _remotePinError = null;
                            });
                          } else {
                            setState(() {
                              _remotePinError = "Mật khẩu không đúng!";
                              _remotePinDraft = "";
                            });
                          }
                        } else if (_remotePinDraft.length < 8) {
                          setState(() {
                            _remotePinDraft += d;
                            _remotePinError = null;
                          });
                        }
                      },
                      child: Container(
                        width: 82,
                        height: 42,
                        decoration: BoxDecoration(
                          color: d == 'Mở'
                              ? Colors.green.withOpacity(0.35)
                              : (d == 'Xóa'
                                  ? Colors.redAccent.withOpacity(0.25)
                                  : Colors.white12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.white24),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          d,
                          style: TextStyle(
                            color: d == 'Mở'
                                ? Colors.greenAccent
                                : Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    const speedOptions = <({String label, double value})>[
      (label: "Chậm", value: 30.0),
      (label: "Vừa", value: 48.0),
      (label: "Nhanh", value: 68.0),
      (label: "Rất nhanh", value: 90.0),
    ];
    const sizeOptions = <({String label, double value})>[
      (label: "Nhỏ", value: 16.0),
      (label: "Vừa", value: 20.0),
      (label: "Lớn", value: 25.0),
      (label: "Rất lớn", value: 30.0),
    ];

    final bool isEditingGreeting = _editingTvMarqueeTab == 1;
    final double activeSpeed =
        isEditingGreeting ? _tvGreetingSpeed : _tvSongSpeed;
    final double activeSize = isEditingGreeting ? _tvGreetingSize : _tvSongSize;
    final int activeColorIdx =
        isEditingGreeting ? _tvGreetingColor : _tvSongColor;
    final Color activeColor = _tvMarqueePalette[
        activeColorIdx.clamp(0, _tvMarqueePalette.length - 1)];

    final String previewText = isEditingGreeting
        ? (_tvGreetingText.trim().isNotEmpty
            ? "🎉  ${_tvGreetingText.trim()}  🎉"
            : "(Lời chào đang tắt)")
        : "▶ [ĐANG PHÁT - FULL HD] Karaoke Baokara      ✦      ⏭ [BÀI TIẾP THEO]";

    final List<Map<String, dynamic>> settingTabs = [
      {'label': 'Điều khiển', 'icon': Icons.tune_rounded},
      {'label': 'Thông tin', 'icon': Icons.info_outline_rounded},
    ];

    Widget buildCard({required Widget child}) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.06),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white12),
        ),
        child: child,
      );
    }

    Widget buildSectionTitle(IconData icon, String title, Color color) {
      return Row(
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 6),
          Text(
            title,
            style: TextStyle(
              color: color,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      );
    }

    List<Widget> buildTabContent() {
      final int tabIdx = _remoteSettingsTab.clamp(0, settingTabs.length - 1);
      switch (tabIdx) {
        case 0:
          return [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _isConnected
                    ? Colors.green.withOpacity(0.16)
                    : Colors.orange.withOpacity(0.14),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color:
                      _isConnected ? Colors.greenAccent : Colors.orangeAccent,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _isConnected ? Icons.tv_rounded : Icons.tv_off_rounded,
                    color: _isConnected
                        ? Colors.greenAccent
                        : Colors.orangeAccent,
                    size: 26,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isConnected
                              ? "Đã kết nối & đồng bộ TV"
                              : "Chưa kết nối với TV Baokara",
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 13.5,
                          ),
                        ),
                        Text(
                          _isConnected
                              ? "Mọi thay đổi bên dưới sẽ áp dụng trực tiếp lên TV"
                              : "Bấm Nối Tivi để quét QR hoặc tự dò mạng Wi-Fi",
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor:
                          _isConnected ? Colors.white12 : Colors.orange,
                    ),
                    onPressed: _isConnected
                        ? () => _sendCommandToTv({'action': 'GET_TV_SETTINGS'})
                        : _showConnectionMenu,
                    child: Text(
                      _isConnected ? "Đồng bộ lại" : "Nối Tivi",
                      style:
                          const TextStyle(color: Colors.white, fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            buildCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  buildSectionTitle(Icons.settings_display_rounded,
                      "ĐIỀU KHIỂN PHÁT & HIỂN THỊ TV", Colors.cyanAccent),
                  const SizedBox(height: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        "Độ nét Video trên TV:",
                        style: TextStyle(color: Colors.white70, fontSize: 12.5),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _buildRemoteSettingPill(
                            label: "Auto",
                            selected: _tvMaxResolution <= 0,
                            activeColor: Colors.cyanAccent,
                            onTap: () => _applyResolutionSelection(0, forTv: true),
                          ),
                          _buildRemoteSettingPill(
                            label: "4K 2160p",
                            selected: _tvMaxResolution >= 2160,
                            activeColor: Colors.amberAccent,
                            onTap: () =>
                                _applyResolutionSelection(2160, forTv: true),
                          ),
                          _buildRemoteSettingPill(
                            label: "1080p",
                            selected: _tvMaxResolution == 1080,
                            activeColor: Colors.greenAccent,
                            onTap: () =>
                                _applyResolutionSelection(1080, forTv: true),
                          ),
                          _buildRemoteSettingPill(
                            label: "720p",
                            selected: _tvMaxResolution == 720,
                            activeColor: Colors.greenAccent,
                            onTap: () =>
                                _applyResolutionSelection(720, forTv: true),
                          ),
                          _buildRemoteSettingPill(
                            label: "480p",
                            selected:
                                _tvMaxResolution > 0 && _tvMaxResolution <= 480,
                            activeColor: Colors.greenAccent,
                            onTap: () =>
                                _applyResolutionSelection(480, forTv: true),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    activeColor: Colors.cyanAccent,
                    title: const Text(
                      "Tắt lời hát trên TV (Chuyển bản Beat/Karaoke)",
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    value: _tvVocalOff,
                    onChanged: (v) {
                      setState(() => _tvVocalOff = v);
                      _sendCommandToTv(
                          {'action': 'SET_VOCAL_OFF', 'vocalOff': v});
                    },
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    activeColor: Colors.amberAccent,
                    title: const Text(
                      "Chấm điểm Karaoke khi kết thúc bài",
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    value: _tvScoringEnabled,
                    onChanged: (v) {
                      setState(() => _tvScoringEnabled = v);
                      _pushTvSettingsUpdate({'scoringEnabled': v});
                    },
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    activeColor: Colors.greenAccent,
                    title: const Text(
                      "Hiện danh sách Đề xuất bài hát trên TV",
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    value: _tvShowRecommendations,
                    onChanged: (v) {
                      setState(() => _tvShowRecommendations = v);
                      _pushTvSettingsUpdate({'showRecommendations': v});
                    },
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    activeColor: Colors.cyanAccent,
                    title: const Text(
                      "Hiện Thanh tìm kiếm & các nút trên TV",
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    value: _tvShowSearchControls,
                    onChanged: (v) {
                      setState(() => _tvShowSearchControls = v);
                      _pushTvSettingsUpdate({'showSearchControls': v});
                    },
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    activeColor: Colors.greenAccent,
                    title: const Text(
                      "Tự mở Baokara khi bật TV / TV Box",
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    value: _tvAutoStartOnBoot,
                    onChanged: (v) {
                      setState(() => _tvAutoStartOnBoot = v);
                      _pushTvSettingsUpdate({'autoStartOnBoot': v});
                    },
                  ),
                ],
              ),
            ),
          ];
        default:
          return [
            buildCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  buildSectionTitle(Icons.info_outline_rounded,
                      "THÔNG TIN PHẦN MỀM", Colors.amberAccent),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text("Ứng dụng:",
                          style:
                              TextStyle(color: Colors.white70, fontSize: 12.5)),
                      Text(
                          kIsTvOnlyFlavor
                              ? "Baokara TV Remote"
                              : (kIsDirectOnlyFlavor
                                  ? "Baokara Ca Trực Tiếp"
                                  : "Baokara Remote (All-in-One)"),
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 12.5)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text("Phiên bản:",
                          style:
                              TextStyle(color: Colors.white70, fontSize: 12.5)),
                      Text("v1.0.0",
                          style: TextStyle(
                              color: Colors.cyanAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 12.5)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text("Nhà phát triển:",
                          style:
                              TextStyle(color: Colors.white70, fontSize: 12.5)),
                      Text("AnhBaoTV Corporation",
                          style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w500,
                              fontSize: 12.5)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text("Kết nối TV:",
                          style:
                              TextStyle(color: Colors.white70, fontSize: 12.5)),
                      Text(
                        _isConnected ? "Đã kết nối" : "Chưa kết nối",
                        style: TextStyle(
                            color: _isConnected
                                ? Colors.greenAccent
                                : Colors.orangeAccent,
                            fontWeight: FontWeight.bold,
                            fontSize: 12.5),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.amber[700],
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: _isCheckingRemoteUpdate
                          ? null
                          : _checkRemoteForUpdate,
                      icon: _isCheckingRemoteUpdate
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.black))
                          : const Icon(Icons.system_update_rounded, size: 18),
                      label: Text(
                        _isCheckingRemoteUpdate
                            ? "Đang kiểm tra..."
                            : "Kiểm tra cập nhật phiên bản mới",
                        style: const TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ];
      }
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Row(
            children: List.generate(settingTabs.length, (i) {
              final selected = _remoteSettingsTab == i;
              final item = settingTabs[i];
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: i < settingTabs.length - 1 ? 6 : 0),
                  child: GestureDetector(
                    onTap: () => setState(() => _remoteSettingsTab = i),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          vertical: 8, horizontal: 4),
                      decoration: BoxDecoration(
                        color: selected
                            ? Colors.amberAccent.withOpacity(0.22)
                            : Colors.white10,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: selected ? Colors.amberAccent : Colors.white12,
                          width: selected ? 1.5 : 1,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            item['icon'] as IconData,
                            size: 16,
                            color:
                                selected ? Colors.amberAccent : Colors.white70,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            item['label'] as String,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color:
                                  selected ? Colors.amberAccent : Colors.white70,
                              fontSize: 11,
                              fontWeight: selected
                                  ? FontWeight.bold
                                  : FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
            children: buildTabContent(),
          ),
        ),
      ],
    );
  }

  Widget _buildBottomNav() {
    return BottomNavigationBar(
      type: BottomNavigationBarType.fixed,
      currentIndex: _currentIndex,
      onTap: (i) {
        FocusManager.instance.primaryFocus?.unfocus();
        setState(() => _currentIndex = i);
      },
      backgroundColor: Colors.black,
      selectedItemColor: Colors.purpleAccent,
      unselectedItemColor: Colors.white54,
      selectedFontSize: 11,
      unselectedFontSize: 10,
      items: [
        const BottomNavigationBarItem(
            icon: Icon(Icons.music_note), label: "Bài hát"),
        BottomNavigationBarItem(
          icon: Badge(
            label: Text("${_queue.length}"),
            isLabelVisible: _queue.isNotEmpty,
            child: const Icon(Icons.queue_music),
          ),
          label: "Danh sách",
        ),
        const BottomNavigationBarItem(
            icon: Icon(Icons.person_search_rounded), label: "Ca sĩ"),
      ],
    );
  }

  void _showSnack(String text, {Color color = Colors.red}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: color,
      duration: const Duration(seconds: 2),
    ));
  }
}

class QRScannerScreen extends StatefulWidget {
  const QRScannerScreen({super.key});
  @override
  State<QRScannerScreen> createState() => _QRScannerScreenState();
}

class _QRScannerScreenState extends State<QRScannerScreen> {
  bool _isProcessing = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: const Text("Quét mã QR trên Tivi"),
          backgroundColor: Colors.black),
      body: MobileScanner(
        onDetect: (capture) {
          if (_isProcessing) return;
          final List<Barcode> barcodes = capture.barcodes;
          for (final barcode in barcodes) {
            if (barcode.rawValue != null) {
              String raw = barcode.rawValue!;
              final cleanIp = _MainRemoteScreenState._sanitizeIpInput(raw);
              if (cleanIp == null) continue;
              setState(() => _isProcessing = true);

              showDialog(
                context: context,
                barrierDismissible: false,
                builder: (context) => AlertDialog(
                  backgroundColor: const Color(0xFF2D1B4E),
                  title: const Text("TÌM THẤY TIVI",
                      style: TextStyle(
                          color: Colors.greenAccent,
                          fontWeight: FontWeight.bold)),
                  content: Text(
                      "Địa chỉ IP: $cleanIp\n\nSếp có muốn kết nối với Tivi này không?",
                      style: const TextStyle(color: Colors.white)),
                  actions: [
                    TextButton(
                        onPressed: () {
                          Navigator.pop(context);
                          setState(() => _isProcessing = false);
                        },
                        child: const Text("Quét lại",
                            style: TextStyle(color: Colors.white54))),
                    ElevatedButton(
                        style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.purple),
                        onPressed: () {
                          Navigator.pop(context);
                          Navigator.pop(context, cleanIp);
                        },
                        child: const Text("Kết Nối Ngay",
                            style: TextStyle(color: Colors.white))),
                  ],
                ),
              );
              break;
            }
          }
        },
      ),
    );
  }
}
