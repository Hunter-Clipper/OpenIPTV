// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/models/profile.dart';
import 'package:open_iptv/core/models/source.dart';
import 'package:open_iptv/core/services/channel_customisation.dart';
import 'package:open_iptv/core/services/organizer_backend.dart';
import 'package:open_iptv/core/services/organizer_server.dart';

Channel ch(String id, int n, String group) => Channel(
    id: id,
    sourceId: 's1',
    name: 'Chan $id',
    streamUrl: 'http://x/$id',
    sortOrder: n,
    groupTitle: group);

Profile profile({
  List<String> hiddenCategories = const [],
  Map<String, String> categoryNames = const {},
  List<String> categoryOrder = const [],
  List<String> favs = const [],
}) =>
    Profile(
      id: 'p',
      name: 'P',
      avatarEmoji: 'x',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      hiddenCategories: hiddenCategories,
      categoryNames: categoryNames,
      categoryOrder: categoryOrder,
      favoriteChannelIds: favs,
    );

OrganizerData data({
  Profile? p,
  ChannelCustom custom = ChannelCustom.empty,
  String sort = 'provider',
  List<String> playlistOrder = const [],
}) =>
    OrganizerData(
      profile: p ?? profile(),
      custom: custom,
      playlistOrder: playlistOrder,
      sources: [
        Source(id: 's1', nickname: 'One', type: SourceType.m3u),
        Source(id: 's2', nickname: 'Two', type: SourceType.m3u),
      ],
      channels: [
        ch('a', 0, 'News'),
        ch('b', 1, 'News'),
        ch('c', 2, 'Sport'),
        ch('d', 3, 'Kids'),
      ],
      sort: sort,
    );

void main() {
  group('overview', () {
    test('lists playlists and categories with counts, hidden ones marked', () {
      final o = organizerOverview(
          data(p: profile(hiddenCategories: ['Kids'], categoryNames: {'News': 'Headlines'})));
      expect((o['playlists'] as List).map((p) => (p as Map)['id']), ['s1', 's2']);
      final cats = o['categories'] as List;
      expect(cats.map((c) => (c as Map)['name']), ['News', 'Sport', 'Kids']);
      expect((cats[0] as Map)['label'], 'Headlines');
      expect((cats[0] as Map)['count'], 2);
      expect((cats[2] as Map)['hidden'], true);
    });

    test('names are tidied like the TV does, until the user renames', () {
      final d = OrganizerData(
        profile: profile(categoryNames: {'Sport': 'My Sport'}),
        custom: const ChannelCustom(names: {'a': 'Mine'}),
        playlistOrder: const [],
        sources: const [],
        channels: [ch('a', 0, 'News'), ch('b', 1, 'Sport')],
        sort: 'provider',
        tidy: (s) => s.toUpperCase(),
      );
      final cats = organizerOverview(d)['categories'] as List;
      expect((cats[0] as Map)['label'], 'NEWS');
      expect((cats[0] as Map)['default'], 'NEWS');
      expect((cats[1] as Map)['label'], 'My Sport');
      final page = organizerChannelBatch(d, offset: 0, limit: 10);
      final names = (page['channels'] as List).map((c) => (c as Map)['name']);
      expect(names, ['Mine', 'CHAN B']);
    });

    test('follows the profile category order', () {
      final o = organizerOverview(data(p: profile(categoryOrder: ['Kids', 'News'])));
      expect((o['categories'] as List).map((c) => (c as Map)['name']),
          ['Kids', 'News', 'Sport']);
    });

    test('playlists follow the saved order', () {
      final o = organizerOverview(data(playlistOrder: ['s2', 's1']));
      expect((o['playlists'] as List).map((p) => (p as Map)['id']), ['s2', 's1']);
    });

    test('revision changes when the arrangement does', () {
      final a = organizerRevision(data());
      expect(organizerRevision(data()), a);
      expect(organizerRevision(data(playlistOrder: ['s2'])), isNot(a));
      expect(
          organizerRevision(data(custom: const ChannelCustom(order: ['a']))),
          isNot(a));
    });
  });

  group('channel batches', () {
    test('every channel, in the provider order, with its categories', () {
      final p = organizerChannelBatch(
          data(custom: const ChannelCustom(order: ['d', 'a'])),
          offset: 0,
          limit: 10);
      expect(p['total'], 4);
      final list = (p['channels'] as List).cast<Map>();
      // The saved order is sent separately; here it is still provider order.
      expect(list.map((c) => c['id']), ['a', 'b', 'c', 'd']);
      expect(list[0]['cats'], ['News']);
    });

    test('batches page through the list', () {
      final p = organizerChannelBatch(data(), offset: 2, limit: 1);
      expect(((p['channels'] as List).single as Map)['id'], 'c');
      expect(p['total'], 4);
    });

    test('hidden, favourite and renamed channels are marked; the rest is lean',
        () {
      final d = data(
          p: profile(favs: ['b']),
          custom: const ChannelCustom(hidden: {'a'}, names: {'c': 'Mine'}));
      final list = (organizerChannelBatch(d, offset: 0, limit: 10)['channels']
              as List)
          .cast<Map>();
      expect(list[0]['hidden'], true);
      expect(list[1]['fav'], true);
      expect(list[1].containsKey('hidden'), isFalse);
      expect(list[1].containsKey('default'), isFalse);
      expect(list[1].containsKey('original'), isFalse);
      expect(list[2]['name'], 'Mine');
      expect(list[2]['default'], 'Chan c');
    });

    test('the overview carries the saved order', () {
      final o = organizerOverview(
          data(custom: const ChannelCustom(order: ['b', 'a'])));
      expect(o['order'], ['b', 'a']);
    });
  });

  group('applying a draft', () {
    test('categories: order, hidden and names; unknown ones ignored', () {
      final c = organizerApplyDraft(
          data(p: profile(hiddenCategories: ['Old gone'])), {
        'categories': {
          'order': ['Sport', 'News', 'Nope'],
          'hidden': ['Kids', 'Nope'],
          'names': {'News': '  Headlines ', 'Sport': '', 'Nope': 'x'},
        }
      });
      expect(c.categoryOrder, ['Sport', 'News']);
      expect(c.hiddenCategories, ['Old gone', 'Kids']);
      expect(c.categoryNames, {'News': 'Headlines'});
    });

    test('channels: hide, unhide, rename, arrange', () {
      final c = organizerApplyDraft(
          data(custom: const ChannelCustom(hidden: {'a'}, names: {'c': 'Old'})), {
        'channels': {
          'unhide': ['a'],
          'hide': ['b', 'zzz'],
          'rename': {'c': 'New', 'd': 'Dee', 'a': ''},
          'arrange': [
            ['d', 'c']
          ],
        }
      });
      expect(c.custom!.hidden, {'b'});
      expect(c.custom!.names, {'c': 'New', 'd': 'Dee'});
      expect(c.custom!.order, ['d', 'c']);
    });

    test('a very long name is cut', () {
      final c = organizerApplyDraft(data(), {
        'channels': {
          'rename': {'a': 'x' * 500}
        }
      });
      expect(c.custom!.names['a']!.length, 200);
    });

    test('playlists and sort', () {
      final c = organizerApplyDraft(data(), {
        'playlists': {
          'order': ['s2', 'bad', 's1']
        },
        'sort': 'custom',
      });
      expect(c.playlistOrder, ['s2', 's1']);
      expect(c.sort, 'custom');
      expect(organizerApplyDraft(data(), {'sort': 'evil'}).sort, isNull);
    });

    test('an empty or junk draft changes nothing', () {
      final c = organizerApplyDraft(data(), {'channels': 5, 'categories': []});
      expect(c.custom, isNull);
      expect(c.categoryOrder, isNull);
      expect(c.playlistOrder, isNull);
    });
  });

  group('AppOrganizerBackend', () {
    test('a draft built on an old revision is refused and changes nothing',
        () async {
      var d = data();
      OrganizerChanges? applied;
      final b = AppOrganizerBackend(
        load: () async => d,
        apply: (c) async => applied = c,
      );
      final r = await b.save({'sort': 'az'}, 'stale');
      expect(r.conflict, isTrue);
      expect(applied, isNull);

      final ok = await b.save({'sort': 'az'}, organizerRevision(d));
      expect(ok.conflict, isFalse);
      expect(applied!.sort, 'az');
    });
  });
}
