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
    super.dispose();
  }

  Future<void> command(String op) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final raw = await gFFI.invokeMethodWithResult<String>('tailnet', op);
      if (raw == null) throw StateError('Tailscale did not respond');
      final result = jsonDecode(raw) as Map<String, dynamic>;
      if (mounted) setState(() { data = result; error = result['error']; });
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
        SwitchListTile(
          title: const Text('Tailscale'),
          subtitle: Text(zh ? '打开应用时自动连接' : 'Connect when the app opens'),
          value: enabled,
          onChanged: busy ? null : (v) => command(v ? 'enable' : 'disable'),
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
