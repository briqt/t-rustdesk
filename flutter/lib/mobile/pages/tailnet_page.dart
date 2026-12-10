import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../common.dart';

class TailnetPage extends StatefulWidget {
  const TailnetPage({super.key});

  @override
  State<TailnetPage> createState() => _TailnetState();
}

class _TailnetState extends State<TailnetPage> {
  Timer? timer;
  final control = TextEditingController();
  final authKey = TextEditingController();
  bool initialized = false;
  Map<String, dynamic> data = {};
  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    command('status');
    timer = Timer.periodic(const Duration(seconds: 2), (_) => command('status'));
  }

  @override
  void dispose() {
    timer?.cancel();
    control.dispose();
    authKey.dispose();
    super.dispose();
  }

  Future<void> command(String op) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final args = <String, String>{'op': op};
      if (op == 'enable') {
        args['control'] = control.text.trim();
        args['authKey'] = authKey.text.trim();
      }
      final raw = await gFFI.invokeMethodWithResult<String>('tailnet', args);
      if (raw == null) throw StateError('Tailscale did not respond');
      final result = jsonDecode(raw) as Map<String, dynamic>;
      if (!mounted) return;
      if (!initialized) {
        control.text = result['control'] ?? '';
        initialized = true;
      }
      if (op == 'enable' && result['enabled'] == true) authKey.clear();
      setState(() { data = result; error = result['error']; });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = data['enabled'] == true;
    final url = Uri.tryParse(data['url'] ?? '');
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return Scaffold(
      appBar: AppBar(title: const Text('Tailscale')),
      body: ListView(children: [
        if (initialized && !enabled) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: TextField(controller: control, keyboardType: TextInputType.url,
              autocorrect: false, enableSuggestions: false,
              decoration: InputDecoration(labelText: zh ? '控制服务器地址' : 'Control server URL',
                helperText: zh ? '使用官方 Tailscale 时留空' : 'Leave empty for the official Tailscale service')),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: TextField(controller: authKey, obscureText: true,
              autocorrect: false, enableSuggestions: false,
              decoration: InputDecoration(labelText: zh ? '授权密钥（可选）' : 'Auth key (optional)')),
          ),
        ],
        SwitchListTile(
          title: const Text('Tailscale'),
          subtitle: Text(zh ? '打开应用时自动连接' : 'Connect when the app opens'),
          value: enabled,
          onChanged: busy || !initialized ? null : (v) => command(v ? 'enable' : 'disable'),
        ),
        if (enabled) ListTile(
          title: Text(data['state'] ?? ''),
          subtitle: data['ip'] == null ? null : SelectableText(data['ip']),
        ),
        if (error != null) ListTile(title: Text(error!)),
        if (enabled && url != null && url.scheme == 'https')
          ListTile(title: Text(zh ? '在浏览器中登录' : 'Sign in with browser'),
            onTap: () => launchUrl(url, mode: LaunchMode.externalApplication)),
        if (enabled && data['state'] == 'NeedsLogin' && (data['url'] ?? '') == '')
          ListTile(title: Text(zh ? '登录' : 'Sign in'), onTap: () => command('login')),
        if (enabled && data['state'] == 'Running')
          ListTile(title: Text(zh ? '退出登录' : 'Sign out'), onTap: () => command('logout')),
      ]),
    );
  }
}
