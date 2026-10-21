/// AGN Studios — Flutter app entry point.
/// Starts embedded Rust backend, then launches the chat UI.
/// On first run, shows OOBE wizard. If backend fails, still enters main UI
/// with an error banner instead of being stuck on the splash screen.
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'services/agn_api.dart';
import 'services/agn_theme.dart';
import 'services/backend_service.dart';
import 'screens/main_screen.dart';
import 'screens/oobe_screen.dart';

void main() {
  // Allow cleartext HTTP via dart:io
  HttpOverrides.global = _MyHttpOverrides();
  // Ensure Flutter bindings are initialized before any plugin calls
  WidgetsFlutterBinding.ensureInitialized();
  debugPrint('[AGN] main() — app starting');
  runApp(const AgnApp());
}

class _MyHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback = (cert, host, port) => true;
    return client;
  }
}

class AgnApp extends StatefulWidget {
  const AgnApp({super.key});
  @override
  State<AgnApp> createState() => _AgnAppState();
}

class _AgnAppState extends State<AgnApp> with WidgetsBindingObserver {
  final _backend = BackendService();
  bool _backendReady = false;
  bool _backendFailed = false;
  String _backendError = '';
  String _status = '正在启动后端...';
  bool _oobeCompleted = false;
  bool _checkingOobe = true;
  String _debugLog = ''; // visible debug string

  void _log(String msg) {
    debugPrint('[AGN] $msg');
    _debugLog += '$msg\n';
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _log('initState — calling _checkOobeAndStart');
    _checkOobeAndStart();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _backend.stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _log('lifecycle: $state');
    if (state == AppLifecycleState.detached) {
      _backend.stop();
    }
  }

  Future<void> _checkOobeAndStart() async {
    _log('_checkOobeAndStart — begin');
    try {
      // Timeout wrapper — SharedPreferences should return quickly
      final oobeDone = await OobeScreen.isCompleted()
          .timeout(const Duration(seconds: 5), onTimeout: () {
        _log('isCompleted() timed out after 5s — treating as false');
        return false;
      });
      _log('isCompleted() returned: $oobeDone');
      if (!mounted) return;
      setState(() {
        _oobeCompleted = oobeDone;
        _checkingOobe = false;
      });
      if (oobeDone) {
        _log('OOBE already done — starting backend');
        await _initBackend();
      } else {
        _log('OOBE not done — showing wizard');
      }
    } catch (e, st) {
      _log('_checkOobeAndStart ERROR: $e\n$st');
      // Never leave the user stuck — skip OOBE and go straight to backend
      if (mounted) {
        setState(() {
          _checkingOobe = false;
          _oobeCompleted = true; // skip OOBE
        });
        _log('Skipping OOBE due to error, starting backend');
        await _initBackend();
      }
    }
  }

  void _onOobeComplete() {
    _log('OOBE complete callback');
    setState(() {
      _oobeCompleted = true;
      _status = '正在启动后端...';
    });
    _initBackend();
  }

  Future<void> _initBackend() async {
    _log('_initBackend — begin');
    try {
      // Try ping first (maybe already running from a previous launch)
      _log('ping check...');
      final pingOk = await _backend.ping().timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          _log('ping timed out');
          return false;
        },
      );
      if (pingOk) {
        _log('ping success — backend already running');
        if (mounted) {
          setState(() { _backendReady = true; });
        }
        return;
      }
      _log('ping failed — starting backend process');
      // Start embedded backend
      final ok = await _backend.start().timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          _log('backend.start() timed out after 30s');
          return false;
        },
      );
      _log('backend.start() returned: $ok');
      if (!mounted) return;
      setState(() {
        _backendReady = ok;
        _backendFailed = !ok;
        _backendError = ok ? '' : (_backend.lastError.isEmpty
            ? '后端启动失败，请检查存储权限或重启应用'
            : _backend.lastError);
        _status = ok ? '' : '后端启动失败';
      });
    } catch (e, st) {
      _log('_initBackend ERROR: $e\n$st');
      if (mounted) {
        setState(() {
          _backendFailed = true;
          _backendError = '初始化异常: $e';
          _backendReady = false;
        });
      }
    }
  }

  void _retryBackend() {
    _log('retryBackend');
    setState(() {
      _backendFailed = false;
      _backendReady = false;
      _status = '正在重试后端启动...';
    });
    _initBackend();
  }

  @override
  Widget build(BuildContext context) {
    final api = AgnApi(baseUrl: 'http://127.0.0.1:${BackendService.apiPort}');
    return MaterialApp(
      title: 'AGN Studios',
      debugShowCheckedModeBanner: false,
      theme: AgnTheme.dark(),
      home: _buildHome(api),
    );
  }

  Widget _buildHome(AgnApi api) {
    // Phase 1: Checking OOBE status
    if (_checkingOobe) {
      return _buildSplash('正在检查...', showDebug: true);
    }

    // Phase 2: OOBE not completed — show wizard
    if (!_oobeCompleted) {
      return OobeScreen(onComplete: _onOobeComplete);
    }

    // Phase 3: Backend ready — go to main screen
    if (_backendReady) {
      return MainScreen(api: api);
    }

    // Phase 4: Backend failed — still enter main screen with error banner
    if (_backendFailed) {
      return MainScreen(
        api: api,
        backendError: _backendError,
        onRetryBackend: _retryBackend,
      );
    }

    // Phase 5: Still loading
    return _buildSplash(_status, showDebug: true);
  }

  Widget _buildSplash(String status, {bool showDebug = false}) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ShaderMask(
              shaderCallback: (b) => const LinearGradient(
                colors: [Color(0xFFE94560), Color(0xFF533483)],
              ).createShader(b),
              child: const Text('⚡ AGN', style: TextStyle(
                fontSize: 36, fontWeight: FontWeight.bold, color: Colors.white)),
            ),
            const SizedBox(height: 24),
            const SizedBox(width: 24, height: 24,
              child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(height: 12),
            Text(status, style: TextStyle(fontSize: 12, color: Colors.grey[500])),
            if (showDebug && _debugLog.isNotEmpty) ...[
              const SizedBox(height: 24),
              Container(
                constraints: const BoxConstraints(maxHeight: 200),
                padding: const EdgeInsets.all(8),
                margin: const EdgeInsets.symmetric(horizontal: 24),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _debugLog,
                    style: const TextStyle(
                      fontSize: 10,
                      color: Colors.green,
                      fontFamily: 'monospace',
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
}