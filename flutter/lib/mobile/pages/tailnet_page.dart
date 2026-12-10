import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:settings_ui/settings_ui.dart';
import 'package:url_launcher/url_launcher.dart';

typedef TailnetRequest = Future<String?> Function(Map<String, dynamic>);

String _message(Object e) =>
    e is PlatformException ? e.message ?? e.code : e.toString();

class TailnetPage extends StatefulWidget {
  const TailnetPage({super.key, required this.request});
  final TailnetRequest request;

  @override
  State<TailnetPage> createState() => _TailnetState();
}

class _TailnetState extends State<TailnetPage> {
  Timer? timer;
  Map<String, dynamic> data = {};
  String? operation;
  String? error;
  String? statusError;
  bool refreshing = false;

  Future<Map<String, dynamic>> request(Map<String, dynamic> args) async {
    final raw = await widget.request(args);
    if (raw == null) throw StateError('Tailscale did not respond');
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  int revision = 0;

  bool get zh => Localizations.localeOf(context).languageCode == 'zh';
  String label(String en, String cn) => zh ? cn : en;

  @override
  void initState() {
    super.initState();
    refresh();
    timer = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> refresh() async {
    if (refreshing || operation != null) return;
    refreshing = true;
    final before = revision;
    try {
      final next = await request({'op': 'status'});
      if (mounted && revision == before) {
        setState(() { data = next; statusError = null; });
      }
    } catch (e) {
      if (mounted && revision == before) {
        setState(() => statusError = _message(e));
      }
    } finally {
      refreshing = false;
    }
  }

  Future<void> run(String op, [Map<String, dynamic> args = const {}]) async {
    if (operation != null) return;
    revision++;
    setState(() { operation = op; error = null; });
    try {
      final next = await request({'op': op, ...args});
      if (mounted) setState(() => data = next);
    } finally {
      if (mounted) setState(() => operation = null);
    }
  }

  Future<void> action(String op, [Map<String, dynamic> args = const {}]) async {
    try {
      await run(op, args);
    } catch (e) {
      if (mounted) setState(() => error = _message(e));
    }
  }

  Future<void> configure() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ConnectionDialog(
        initialServer: data['control'] ?? '',
        zh: zh,
        save: (server, key) => run('save', {'control': server, 'authKey': key}),
      ),
    );
  }

  String connectionStatus(String state) {
    if (operation == 'connect' || operation == 'save') return label('Connecting…', '正在连接…');
    if (operation == 'disconnect') return label('Disconnecting…', '正在断开…');
    switch (state) {
      case 'Running': return label('Connected', '已连接');
      case 'NeedsLogin': return label('Sign-in required', '等待登录');
      case 'NeedsMachineAuth': return label('Awaiting device approval', '等待设备审批');
      case 'Starting': case 'NoState': return label('Connecting…', '正在连接…');
      case 'Stopped': case 'Off': return label('Disconnected', '未连接');
      default: return state;
    }
  }

  Future<void> signOut() async {
    final confirm = await showDialog<bool>(context: context, builder: (ctx) =>
        AlertDialog(title: Text(label('Sign out of Tailscale?', '退出 Tailscale 登录？')),
          content: Text(label('You will need to sign in again to reconnect.', '下次连接需要重新登录。')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(label('Cancel', '取消'))),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(label('Sign out', '退出登录'))),
          ]));
    if (mounted && confirm == true) await action('logout');
  }

  @override
  Widget build(BuildContext context) {
    final ready = data.isNotEmpty;
    final active = data['active'] == true;
    final configured = data['configured'] == true;
    final server = data['control'] as String? ?? '';
    final state = data['state'] as String? ?? 'Off';
    final ip = data['ip'] as String?;
    final url = Uri.tryParse(data['url'] ?? '');
    final busy = operation != null;
    final failure = error ?? statusError ?? (data['error'] as String?);
    return Scaffold(
      appBar: AppBar(title: const Text('Tailscale'), centerTitle: true,
        actions: [
          if (state == 'Running')
            PopupMenuButton<String>(onSelected: (_) => signOut(), itemBuilder: (_) => [
              PopupMenuItem(value: 'logout', child: Text(label('Sign out', '退出登录'))),
            ]),
        ],
      ),
      body: !ready && failure == null
          ? const Center(child: CircularProgressIndicator())
          : SettingsList(sections: [
              SettingsSection(tiles: [
                SettingsTile.navigation(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(configured ? label('Server', '服务器') : label('Set up connection', '配置连接')),
                  trailing: const Icon(Icons.chevron_right),
                  description: configured ? Text(server.isEmpty ? 'Tailscale' : server) : null,
                  onPressed: busy || !ready ? null : (_) => configure(),
                ),
                SettingsTile(
                  leading: const Icon(Icons.link),
                  title: Text(label('Status', '连接状态')),
                  value: Text(connectionStatus(state)),
                ),
                if (state == 'Running' && ip != null)
                  SettingsTile(
                    title: const Text('Tailscale IP'),
                    description: Text(ip),
                    trailing: const Icon(Icons.copy),
                    onPressed: (_) async {
                      await Clipboard.setData(ClipboardData(text: ip));
                      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(label('IP address copied', '已复制 IP 地址'))));
                    },
                  ),
                if (configured)
                  SettingsTile(
                    leading: Icon(active ? Icons.link_off : Icons.link),
                    title: Text(active ? label('Disconnect', '断开连接') : label('Connect', '连接')),
                    onPressed: busy ? null : (_) => action(active ? 'disconnect' : 'connect'),
                  ),
                if (active && state == 'NeedsLogin' && url?.scheme == 'https')
                  SettingsTile(
                    title: Text(label('Sign in with browser', '在浏览器中登录')),
                    onPressed: busy ? null : (_) async {
                      try {
                        if (!await launchUrl(url!, mode: LaunchMode.externalApplication)) {
                          throw StateError(label('Could not open browser', '无法打开浏览器'));
                        }
                      } catch (e) {
                        if (mounted) setState(() => error = _message(e));
                      }
                    },
                  ),
                if (active && state == 'NeedsLogin' && url?.scheme != 'https')
                  SettingsTile(title: Text(label('Get sign-in link', '获取登录链接')),
                    onPressed: busy ? null : (_) => action('login')),
                if (active && state == 'NeedsLogin' && server.isNotEmpty)
                  SettingsTile(title: Text(label('Enter an auth key', '输入授权密钥')),
                    onPressed: busy ? null : (_) => configure()),
                if (failure != null)
                  SettingsTile(leading: const Icon(Icons.error_outline), title: Text(failure)),
              ]),
              SettingsSection(tiles: [
                SettingsTile.switchTile(
                  leading: const Icon(Icons.autorenew),
                  title: Text(label('Connect on app startup', '打开应用时自动连接')),
                  initialValue: data['autoConnect'] == true,
                  onToggle: busy || !ready ? null : (v) => action('autoConnect', {'value': v}),
                ),
              ]),
            ]),
    );
  }
}

class _ConnectionDialog extends StatefulWidget {
  const _ConnectionDialog({required this.initialServer, required this.zh, required this.save});
  final String initialServer;
  final bool zh;
  final Future<void> Function(String server, String key) save;

  @override
  State<_ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<_ConnectionDialog> {
  final form = GlobalKey<FormState>();
  late final server = TextEditingController(text: widget.initialServer);
  final keyField = TextEditingController();
  late bool custom = widget.initialServer.isNotEmpty;
  bool saving = false;
  String? error;

  String label(String en, String cn) => widget.zh ? cn : en;

  @override
  void dispose() {
    server.dispose();
    keyField.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (saving || !form.currentState!.validate()) return;
    setState(() { saving = true; error = null; });
    try {
      await widget.save(custom ? server.text.trim() : '', keyField.text.trim());
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() { saving = false; error = _message(e); });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(label('Connection settings', '连接配置')),
      content: SingleChildScrollView(child: Form(
        key: form,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<bool>(
            value: custom,
            isExpanded: true,
            decoration: InputDecoration(labelText: label('Server', '服务器')),
            items: [
              DropdownMenuItem(value: false, child: Text(label('Tailscale (official)', 'Tailscale 官方'))),
              DropdownMenuItem(value: true, child: Text(label('Custom Headscale', '自建 Headscale'))),
            ],
            onChanged: saving ? null : (v) => setState(() {
              custom = v ?? false;
              keyField.clear();
              error = null;
            }),
          ),
          if (custom)
            TextFormField(
              controller: server,
              enabled: !saving,
              keyboardType: TextInputType.url,
              autocorrect: false, enableSuggestions: false,
              decoration: InputDecoration(labelText: label('Server URL', '服务器地址'), hintText: 'https://'),
              validator: (text) {
                final u = Uri.tryParse(text?.trim() ?? '');
                return u != null && u.scheme == 'https' && u.host.isNotEmpty &&
                    u.userInfo.isEmpty && !u.hasQuery && !u.hasFragment
                    ? null : label('Enter an HTTPS server URL', '请输入有效的 HTTPS 地址');
              },
            ),
          TextFormField(
            controller: keyField, enabled: !saving,
            obscureText: true, autocorrect: false, enableSuggestions: false,
            decoration: InputDecoration(labelText: label('Auth key (optional)', '授权密钥（可选）')),
            onFieldSubmitted: (_) => submit(),
          ),
          if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]),
      )),
      actions: [
        TextButton(onPressed: saving ? null : () => Navigator.of(context).pop(), child: Text(label('Cancel', '取消'))),
        ElevatedButton(onPressed: saving ? null : submit,
          child: Text(saving ? label('Connecting…', '正在连接…') : label('Save and connect', '保存并连接'))),
      ],
    );
  }
}
