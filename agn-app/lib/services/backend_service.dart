/// BackendService — manages the embedded Rust AGN server binary.
///
/// On Android, the Rust binary is packaged as libagn.so in the APK's
/// native library directory. Android automatically extracts it to
/// /data/data/<pkg>/lib/ (or lib/arm64/) with correct SELinux context
/// and executable permissions. This avoids the "Permission denied" error
/// that occurs when trying to execute from the app's files directory.
///
/// On first launch, copies the binary from the native lib directory
/// to the app's files directory and starts it as a process.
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

  /// Find the native library directory where Android extracts .so files.
  /// On modern Android, this is typically /data/app/.../lib/arm64/
  /// Accessible via the app's nativeLibraryDir property.
  Future<String?> _findNativeLibDir() async {
    try {
      // Try path_provider's applicationDocumentsDirectory parent chain
      final docsDir = await getApplicationDocumentsDirectory();
      final appDir = docsDir.parent.path; // /data/data/<pkg>
      debugPrint('[AGN] appDir: $appDir');

      // On Android, native libs are in /data/app/.../lib/arm64/
      // But we can also check the /data/data/<pkg>/lib/ symlink
      final libLink = '$appDir/lib';
      if (Directory(libLink).existsSync()) {
        // Try to list contents
        try {
          final entries = Directory(libLink).listSync();
          for (final entry in entries) {
            debugPrint('[AGN] lib entry: ${entry.path}');
          }
        } catch (_) {}
      }

      // The most reliable way: use android.os.Process.getExePath or
      // /proc/self/maps. But simplest: try common paths.
      // On Android 14, /data/data/<pkg>/lib/ is a symlink to the actual dir
      final nativeDir = '$appDir/lib';
      if (Directory(nativeDir).existsSync()) {
        return nativeDir;
      }

      // Fallback: scan /data/app for our package
      final pkgName = 'com.zaxver.agn_app';
      final appRoot = Directory('/data/app');
      if (appRoot.existsSync()) {
        for (final entry in appRoot.listSync()) {
          final libPath = '${entry.path}/lib/arm64';
          if (entry.path.contains(pkgName) && Directory(libPath).existsSync()) {
            debugPrint('[AGN] Found native lib dir: $libPath');
            return libPath;
          }
        }
      }
    } catch (e) {
      debugPrint('[AGN] _findNativeLibDir error: $e');
    }
    return null;
  }

  /// Resolve the binary path. Prefer native lib dir (libagn.so), fallback to
  /// assets extraction.
  Future<String> _ensureBinary() async {
    // Strategy 1: Try to find libagn.so in the native lib directory
    final nativeDir = await _findNativeLibDir();
    if (nativeDir != null) {
      final soPath = '$nativeDir/libagn.so';
      if (File(soPath).existsSync()) {
        debugPrint('[AGN] Using native lib: $soPath');
        // Copy to files/bin/agn to ensure it's executable
        final binDir = await _getAppDir();
        final targetPath = '$binDir/$_binaryName';
        try {
          final srcBytes = File(soPath).readAsBytesSync();
          File(targetPath).writeAsBytesSync(srcBytes);
          // Set executable permissions
          final result = Process.runSync('chmod', ['755', targetPath]);
          if (result.exitCode != 0) {
            debugPrint('[AGN] chmod result: ${result.exitCode} stderr: ${result.stderr}');
          }
          // Verify
          final stat = FileStat.statSync(targetPath);
          debugPrint('[AGN] Copied binary stat: size=${stat.size}, mode=${stat.modeString()}');
          if (stat.size > 0) {
            return targetPath;
          }
        } catch (e) {
          debugPrint('[AGN] Failed to copy from native lib: $e');
        }
      } else {
        debugPrint('[AGN] libagn.so not found at $soPath');
      }
    }

    // Strategy 2: Fall back to assets extraction (may fail on Android 14)
    debugPrint('[AGN] Falling back to assets extraction');
    final binDir = await _getAppDir();
    final targetPath = '$binDir/$_binaryName';
    final versionPath = '$binDir/$_versionFile';

    final currentVersion = '0.1.0';
    bool needsExtract = true;
    if (File(targetPath).existsSync() && File(versionPath).existsSync()) {
      final installedVersion = File(versionPath).readAsStringSync().trim();
      if (installedVersion == currentVersion) {
        needsExtract = false;
      }
    }

    if (needsExtract) {
      debugPrint('[AGN] Extracting AGN binary from assets...');
      try {
        final assetData = await rootBundle.load(_assetPath);
        final bytes = assetData.buffer.asUint8List();
        File(targetPath).writeAsBytesSync(bytes);
        final result = Process.runSync('chmod', ['755', targetPath]);
        if (result.exitCode != 0) {
          debugPrint('[AGN] chmod failed: ${result.stderr}');
        }
        File(versionPath).writeAsStringSync(currentVersion);
        debugPrint('[AGN] Binary extracted to $targetPath (${bytes.length} bytes)');
      } catch (e) {
        debugPrint('[AGN] Failed to extract binary: $e');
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