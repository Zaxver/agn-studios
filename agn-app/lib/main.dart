/// AGN Studios — Flutter app entry point.
/// Starts embedded Rust backend, then launches the chat UI.
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'services/agn_api.dart';
import 'services/agn_theme.dart';
import 'services/backend_service.dart';
import 'screens/main_screen.dart';

void main() {
  // Allow cleartext HTTP via dart:io
  HttpOverrides.global = _MyHttpOverrides();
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
  String _status = '正在启动后端...';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initBackend();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _backend.stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      _backend.stop();
    }
  }

  Future<void> _initBackend() async {
    // Try ping first (maybe already running from a previous launch)
    if (await _backend.ping()) {
      setState(() { _backendReady = true; });
      return;
    }
    // Start embedded backend
    final ok = await _backend.start();
    if (mounted) {
      setState(() {
        _backendReady = ok;
        _status = ok ? '' : '后端启动失败，请检查权限';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = AgnApi(baseUrl: 'http://127.0.0.1:${BackendService.apiPort}');
    return MaterialApp(
      title: 'AGN Studios',
      debugShowCheckedModeBanner: false,
      theme: AgnTheme.dark(),
      home: _backendReady
          ? MainScreen(api: api)
          : _buildSplash(),
    );
  }

  Widget _buildSplash() {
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
            Text(_status, style: TextStyle(fontSize: 12, color: Colors.grey[500])),
          ],
        ),
      ),
    );
  }
}