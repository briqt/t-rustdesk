import 'package:flutter_hbb/utils/fork_release.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> release(String upstream, int revision) => {
  'tag_name': 't-stable-$upstream-r$revision',
  'draft': false,
  'prerelease': false,
  'assets': [
    {'name': 't-rustdesk_stable_$upstream-t${revision}_arm64-v8a.apk', 'state': 'uploaded'},
  ],
};

void main() {
  test('recognizes a newer fork revision and links its release', () {
    final update = availableForkUpdate('1.5.5-t1', release('1.5.5', 2));
    expect(update?.version, '1.5.5-t2');
    expect(update?.url, '$forkReleasesUrl/tag/t-stable-1.5.5-r2');
    expect(availableForkUpdate('1.5.5-t9', release('1.5.5', 10)), isNotNull);
  });

  test('compares upstream before revision and never offers a downgrade', () {
    expect(availableForkUpdate('1.5.9-t12', release('1.5.10', 1)), isNotNull);
    expect(availableForkUpdate('1.5.10-t1', release('1.5.9', 12)), isNull);
    expect(availableForkUpdate('1.5.5-t3', release('1.5.5', 3)), isNull);
    expect(availableForkUpdate('1.5.5-t3', release('1.5.5', 2)), isNull);
  });

  test('rejects incomplete releases and unrecognized versions', () {
    for (final overrides in [
      {'assets': []}, {'draft': true}, {'prerelease': true}, {'tag_name': 'nightly'},
    ]) {
      expect(() => availableForkUpdate('1.5.5-t1', {...release('1.5.5', 2), ...overrides}),
          throwsFormatException);
    }
    expect(() => availableForkUpdate('1.5.5', release('1.5.5', 2)), throwsFormatException);
  });
}
