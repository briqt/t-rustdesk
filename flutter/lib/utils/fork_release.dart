const forkReleasesUrl = 'https://github.com/briqt/t-rustdesk/releases';
const forkLatestApi = 'https://api.github.com/repos/briqt/t-rustdesk/releases/latest';

final _apkVersion = RegExp(r'^(\d+)\.(\d+)\.(\d+)-t(\d+)$');
final _releaseTag = RegExp(r'^t-stable-(\d+)\.(\d+)\.(\d+)-r(\d+)$');

typedef ForkUpdate = ({String version, String url});

ForkUpdate? availableForkUpdate(String installed, Map<String, dynamic> release) {
  final local = _apkVersion.firstMatch(installed);
  final tag = release['tag_name'];
  final latest = tag is String ? _releaseTag.firstMatch(tag) : null;
  if (local == null || latest == null ||
      release['draft'] != false || release['prerelease'] != false) {
    throw const FormatException('Invalid stable release or APK version');
  }

  final version = '${latest[1]}.${latest[2]}.${latest[3]}-t${latest[4]}';
  final apk = 't-rustdesk_stable_${version}_arm64-v8a.apk';
  final assets = release['assets'];
  if (assets is! List || !assets.any((asset) => asset is Map &&
      asset['name'] == apk && asset['state'] == 'uploaded')) {
    throw const FormatException('Stable release APK is unavailable');
  }
  for (var i = 1; i <= 4; i++) {
    final order = int.parse(latest[i]!).compareTo(int.parse(local[i]!));
    if (order > 0) return (version: version, url: '$forkReleasesUrl/tag/$tag');
    if (order < 0) return null;
  }
  return null;
}
