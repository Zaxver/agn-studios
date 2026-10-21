/// BackendService — manages the embedded Rust AGN server binary.
///
/// On first launch or version change, extracts the binary from assets
/// to the app's private directory and starts it as a process.
/// The binary listens on 127.0.0.1:11828 (API) and 11829 (WebUI).
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/foundation.dart';

class BackendService {
  static const _binaryName = 'agn';
  static const _assetPath = 'assets/bin/agn';
  static const _versionFile = 'agn_version.txt';
  static const apiPort = 11828;

  Process? _process;
  bool _isRunning = false;
  String _binaryPath = '';
  String _dataDir = '';
  String _lastError = '';

  /// Last captured error message from the backend.
  String get lastError => _lastError;

  /// Get the app's private data directory (writable + executable).
  Future<String> _getAppDir() async {
    final docsDir = await getApplicationDocumentsDirectory();
    // /data/data/com.zaxver.agn_app/app_flutter -> go up to app dir
    final appDir = docsDir.parent.path;
    // Use files subdir for the binary
    final binDir = '$appDir/files/bin';
    _dataDir = '$appDir/files';
    if (!Directory(binDir).existsSync()) {
      Directory(binDir).createSync(recursive: true);
    }
    return binDir;
  }

  /// Extract the embedded binary to the app's private directory.
  Future<String> _ensureBinary() async {
    final binDir = await _getAppDir();
    final targetPath = '$binDir/$_binaryName';
    final versionPath = '$binDir/$_versionFile';

    // Check if we need to re-extract
    final currentVersion = '0.1.0';
    bool needsExtract = true;
    if (File(targetPath).existsSync() && File(versionPath).existsSync()) {
      final installedVersion = File(versionPath).readAsStringSync().trim();
      if (installedVersion == currentVersion) {
        needsExtract = false;
      }
    }

    if (needsExtract) {
      debugPrint('Extracting AGN binary from assets...');
      try {
        final assetData = await rootBundle.load(_assetPath);
        final bytes = assetData.buffer.asUint8List();
        File(targetPath).writeAsBytesSync(bytes);
        // Make executable
        final result = Process.runSync('chmod', ['755', targetPath]);
        if (result.exitCode != 0) {
          debugPrint('chmod failed: ${result.stderr}');
        }
        File(versionPath).writeAsStringSync(currentVersion);
        debugPrint('AGN binary extracted to $targetPath (${bytes.length} bytes)');
      } catch (e) {
        debugPrint('Failed to extract binary: $e');
        return '';
      }
    }

    return targetPath;
  }

  /// Start the backend server process.
  Future<bool> start() async {
    debugPrint('[AGN] start() called, _isRunning=$_isRunning');
    if (_isRunning) {
      debugPrint('[AGN] Backend already running');
      return true;
    }

    debugPrint('[AGN] Ensuring binary...');
    _binaryPath = await _ensureBinary();
    if (_binaryPath.isEmpty) {
      debugPrint('[AGN] Failed to extract AGN binary');
      _lastError = '无法提取后端二进制文件';
      return false;
    }
    debugPrint('[AGN] Binary path: $_binaryPath');

    // Check binary is executable
    final stat = FileStat.statSync(_binaryPath);
    debugPrint('[AGN] Binary stat: size=${stat.size}, mode=${stat.modeString()}, type=${stat.type}');

    // Ensure data dir exists
    final agnDataDir = '/storage/emulated/0/Download/agn';
    debugPrint('[AGN] Data dir: $agnDataDir');
    if (!Directory(agnDataDir).existsSync()) {
      try { Directory(agnDataDir).createSync(recursive: true); } catch (e) {
        debugPrint('[AGN] Failed to create data dir: $e');
      }
    }

    try {
      // Start the agn server process
      debugPrint('[AGN] Starting process: $_binaryPath serve --no-webui');
      _process = await Process.start(
        _binaryPath,
        ['serve', '--no-webui'],
        workingDirectory: _dataDir,
        environment: {
          'HOME': _dataDir,
          'RUST_LOG': 'info',
        },
      );
      debugPrint('[AGN] Process started, PID: ${_process!.pid}');

      _isRunning = true;

      // Monitor process output
      _process!.stdout.listen((data) {
        debugPrint('AGN: ${String.fromCharCodes(data)}');
      });
      _process!.stderr.listen((data) {
        final stderrStr = String.fromCharCodes(data);
        debugPrint('AGN ERR: $stderrStr');
        // Capture error messages
        if (stderrStr.contains('error') || stderrStr.contains('Error') || stderrStr.contains('panic')) {
          _lastError = stderrStr.trim();
        }
      });

      // Wait for server to start
      int retries = 0;
      while (retries < 10) {
        await Future.delayed(const Duration(milliseconds: 500));
        if (await ping()) {
          debugPrint('[AGN] backend started, PID: ${_process!.pid}');
          return true;
        }
        // Check if process died — exitCode is a Future<int>, only completes when process exits
        // If the Future hasn't completed, the process is still alive
        bool died = false;
        try {
          // Use a short timeout — if it completes, process exited
          await _process!.exitCode.timeout(
            const Duration(milliseconds: 100),
            onTimeout: () => -999, // still running (timeout)
          ).then((code) {
            if (code != -999) {
              died = true;
              _lastError = '后端进程异常退出 (exit code: $code)';
              debugPrint('[AGN] process exited: code=$code');
            }
          });
        } catch (_) {
          // Process still running
        }
        if (died) {
          _isRunning = false;
          return false;
        }
        retries++;
        debugPrint('[AGN] ping retry $retries/10...');
      }
      debugPrint('[AGN] ping failed after $retries retries');
      _lastError = '后端启动超时 — ping 检测失败 (端口 $apiPort)';
      return false;
    } catch (e) {
      debugPrint('Failed to start AGN backend: $e');
      return false;
    }
  }

  /// Stop the backend server.
  void stop() {
    if (_process != null) {
      _process!.kill(ProcessSignal.sigterm);
      _process = null;
      _isRunning = false;
      debugPrint('AGN backend stopped');
    }
  }

  /// Check if the backend is running.
  bool get isRunning => _isRunning;

  /// Check if the backend is responding to HTTP requests.
  Future<bool> ping() async {
    try {
      final client = HttpClient();
      client.badCertificateCallback = (cert, host, port) => true;
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$apiPort/api/conversations'));
      final res = await req.close().timeout(const Duration(seconds: 3));
      client.close();
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Ensure the backend is running (start if not).
  Future<bool> ensureRunning() async {
    if (await ping()) return true;
    if (await start()) {
      int retries = 0;
      while (retries < 5) {
        await Future.delayed(const Duration(seconds: 1));
        if (await ping()) return true;
        retries++;
      }
    }
    return false;
  }
}