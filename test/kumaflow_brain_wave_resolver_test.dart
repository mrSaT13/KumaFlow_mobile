import 'package:flutter_test/flutter_test.dart';
import 'package:kumaflow/models/song.dart';
import 'package:kumaflow/services/kumaflow_brain/kumaflow_brain_mapper.dart';
import 'package:kumaflow/services/kumaflow_brain/kumaflow_brain_wave_resolver.dart';
import 'package:kumaflow/services/subsonic_service.dart';

class _FakeSubsonic extends SubsonicService {
  int active = 0;
  int maxActive = 0;

  @override
  Future<Song?> getSong(String id) async {
    active++;
    if (active > maxActive) maxActive = active;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    active--;
    if (id == 'missing') return null;
    return Song(id: id, title: id);
  }

  @override
  Future<SearchResult> search(
    String query, {
    int artistCount = 20,
    int albumCount = 20,
    int songCount = 20,
    int artistOffset = 0,
    int albumOffset = 0,
    int songOffset = 0,
  }) async {
    return SearchResult(artists: [], albums: [], songs: []);
  }
}

KumaFlowBrainTrack _track(String id) => KumaFlowBrainTrack(
      trackId: id,
      externalId: id,
      title: id,
      artist: '',
      score: 0,
      reason: '',
    );

void main() {
  test('parallel chunks preserve order and report missing', () async {
    final subsonic = _FakeSubsonic();
    final ids = [
      'ext0',
      'ext1',
      'ext2',
      'ext3',
      'ext4',
      'ext5',
      'missing',
      'ext6',
      'ext7',
    ];

    final result = await KumaFlowBrainWaveResolver(subsonic)
        .resolve(ids.map(_track).toList());

    expect(subsonic.maxActive, 4);
    expect(
      result.found.map((r) => r.song.id).toList(),
      ids.where((id) => id != 'missing').toList(),
    );
    expect(result.missing.map((m) => m.trackId).toList(), ['missing']);
  });
}
