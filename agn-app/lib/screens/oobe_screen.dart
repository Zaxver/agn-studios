/// OOBE (Out-Of-Box Experience) screen — first-run setup wizard.
///
/// Steps:
/// 1. Welcome page
/// 2. Storage permission request (Android 13 compatible)
/// 3. Notification permission request (Android 13+)
/// 4. Complete → mark as done via file flag
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:path_provider/path_provider.dart';

class OobeScreen extends StatefulWidget {
  final VoidCallback onComplete;
  const OobeScreen({super.key, required this.onComplete});

  @override
  State<OobeScreen> createState() => _OobeScreenState();

  static Future<String> _getFlagPath() async {
    final docsDir = await getApplicationDocumentsDirectory();
    return '${docsDir.path}/oobe_done.flag';
  }

  static Future<bool> isCompleted() async {
    try {
      final path = await _getFlagPath();
      return File(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  static Future<void> markCompleted() async {
    try {
      final path = await _getFlagPath();
      File(path).writeAsStringSync('done');
    } catch (_) {}
  }
}

class _OobeScreenState extends State<OobeScreen> {
  int _step = 0;
  final _pageCtrl = PageController();
  bool _requesting = false;

  void _next() {
    if (_step < 3) {
      _step++;
      _pageCtrl.animateToPage(_step,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeInOut);
      setState(() {});
    } else {
      OobeScreen.markCompleted().then((_) => widget.onComplete());
    }
  }

  Future<void> _requestStoragePermission() async {
    setState(() => _requesting = true);

    // Android 13+ uses granular media permissions
    // Android 12 and below uses READ/WRITE_EXTERNAL_STORAGE
    List<Permission> permissions;

    if (Platform.isAndroid) {
      // Always request all applicable permissions; permission_handler handles
      // version-appropriate behavior internally
      permissions = [
        Permission.storage,
        Permission.photos,
        Permission.videos,
        Permission.audio,
        Permission.manageExternalStorage,
      ];
    } else {
      permissions = [Permission.storage];
    }

    for (final perm in permissions) {
      try {
        final status = await perm.request();
        debugPrint('Permission ${perm.toString()}: $status');
      } catch (e) {
        debugPrint('Permission request error for ${perm.toString()}: $e');
      }
    }

    setState(() => _requesting = false);
    _next();
  }

  Future<void> _requestNotificationPermission() async {
    setState(() => _requesting = true);
    if (Platform.isAndroid) {
      // Android 13+ requires runtime notification permission
      try {
        final status = await Permission.notification.request();
        debugPrint('Notification permission: $status');
      } catch (e) {
        debugPrint('Notification permission error: $e');
      }
    }
    setState(() => _requesting = false);
    _next();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            // Progress indicator
            LinearProgressIndicator(
              value: (_step + 1) / 4,
              backgroundColor: Colors.white10,
              color: const Color(0xFFE94560),
              minHeight: 3,
            ),
            Expanded(
              child: PageView(
                controller: _pageCtrl,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  _buildWelcomePage(),
                  _buildStoragePermissionPage(),
                  _buildNotificationPermissionPage(),
                  _buildCompletePage(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWelcomePage() {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          ShaderMask(
            shaderCallback: (b) => const LinearGradient(
              colors: [Color(0xFFE94560), Color(0xFF533483)],
            ).createShader(b),
            child: const Icon(Icons.bolt, size: 80, color: Colors.white),
          ),
          const SizedBox(height: 24),
          ShaderMask(
            shaderCallback: (b) => const LinearGradient(
              colors: [Color(0xFFE94560), Color(0xFF533483)],
            ).createShader(b),
            child: const Text('AGN Studios',
                style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                    color: Colors.white)),
          ),
          const SizedBox(height: 16),
          Text(
            'AI Agent 工具站\n\n嵌入式 Rust 后端 + Flutter 原生 UI\n本地运行，隐私优先',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: Colors.grey[400], height: 1.6),
          ),
          const SizedBox(height: 48),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _next,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFE94560),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('开始设置', style: TextStyle(fontSize: 16)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStoragePermissionPage() {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.folder_open, size: 64, color: Color(0xFFE94560)),
          const SizedBox(height: 24),
          const Text('存储权限',
              style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: Colors.white)),
          const SizedBox(height: 16),
          Text(
            'AGN 后端需要访问存储以保存对话数据、执行文件操作和技能。\n\n'
            '• Android 13+ 将请求细分媒体权限\n'
            '• Android 12 及以下将请求外部存储读写权限\n'
            '• 建议授予「所有文件访问」权限以获得完整体验',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.grey[400], height: 1.6),
          ),
          const SizedBox(height: 48),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _requesting ? null : _requestStoragePermission,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFE94560),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: _requesting
                  ? const SizedBox(
                      width: 20, height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Text('授予权限', style: TextStyle(fontSize: 16)),
            ),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: _requesting ? null : _next,
            child: Text('稍后再说', style: TextStyle(color: Colors.grey[600])),
          ),
        ],
      ),
    );
  }

  Widget _buildNotificationPermissionPage() {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.notifications, size: 64, color: Color(0xFFE94560)),
          const SizedBox(height: 24),
          const Text('通知权限',
              style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: Colors.white)),
          const SizedBox(height: 16),
          Text(
            '允许 AGN 在后端运行时发送通知，\n方便你了解任务执行状态。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.grey[400], height: 1.6),
          ),
          const SizedBox(height: 48),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _requesting ? null : _requestNotificationPermission,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFE94560),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: _requesting
                  ? const SizedBox(
                      width: 20, height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Text('允许通知', style: TextStyle(fontSize: 16)),
            ),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: _requesting ? null : _next,
            child: Text('跳过', style: TextStyle(color: Colors.grey[600])),
          ),
        ],
      ),
    );
  }

  Widget _buildCompletePage() {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.check_circle, size: 80, color: Color(0xFF4CAF50)),
          const SizedBox(height: 24),
          const Text('设置完成！',
              style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: Colors.white)),
          const SizedBox(height: 16),
          Text(
            'AGN Studios 已准备就绪。\n正在启动后端服务...',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: Colors.grey[400], height: 1.6),
          ),
          const SizedBox(height: 48),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _next,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFE94560),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('进入 AGN', style: TextStyle(fontSize: 16)),
            ),
          ),
        ],
      ),
    );
  }
}