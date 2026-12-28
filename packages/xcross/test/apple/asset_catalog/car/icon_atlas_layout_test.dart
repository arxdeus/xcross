import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/icon_atlas_layout.dart';

void main() {
  void check(
    String group,
    List<int> sizes,
    int scale,
    List<(int, int, List<(int, int, int)>)> expected,
  ) {
    test(group, () {
      final pages = layoutIconAtlases([
        for (final s in sizes) (key: s, width: s, height: s),
      ], scale: scale);
      expect(pages, hasLength(expected.length));
      for (final (index, page) in pages.indexed) {
        final (width, height, positions) = expected[index];
        expect((page.width, page.height), (width, height));
        expect(page.placements.map((p) => (p.key, p.x, p.y)), positions);
      }
    });
  }

  check(
    'phone 1x',
    [29, 57],
    1,
    [
      (92, 60, [(57, 2, 2), (29, 61, 2)]),
    ],
  );
  check(
    'phone 2x',
    [40, 58, 80, 114, 120],
    2,
    [
      (240, 206, [(120, 2, 2), (114, 124, 2), (80, 2, 124), (58, 84, 124)]),
      (44, 44, [(40, 2, 2)]),
    ],
  );
  check(
    'phone 3x',
    [60, 87, 120, 180],
    3,
    [
      (306, 272, [(180, 2, 2), (120, 184, 2), (87, 2, 184)]),
      (64, 64, [(60, 2, 2)]),
    ],
  );
  check(
    'pad 1x',
    [20, 29, 40, 50, 72, 76],
    1,
    [
      (
        154,
        132,
        [
          (76, 2, 2),
          (72, 80, 2),
          (50, 2, 80),
          (40, 54, 80),
          (29, 96, 80),
          (20, 127, 80),
        ],
      ),
    ],
  );
  check(
    'pad 2x',
    [40, 58, 80, 100, 144, 152, 167],
    2,
    [
      (324, 170, [(167, 2, 2), (152, 171, 2)]),
      (250, 230, [(144, 2, 2), (100, 148, 2), (80, 2, 148)]),
      (104, 62, [(58, 2, 2), (40, 62, 2)]),
    ],
  );
  check('empty', [], 1, []);
  check(
    'oversize',
    [512, 12],
    1,
    [
      (516, 516, [(512, 2, 2)]),
      (16, 16, [(12, 2, 2)]),
    ],
  );
  test('equal heights preserve keys and wrap rows', () {
    final page = layoutIconAtlases([
      for (final key in 'abcde'.split('')) (key: key, width: 10, height: 8),
    ], scale: 1).single;
    expect(page.placements.map((p) => (p.key, p.x, p.y)), [
      ('a', 2, 2),
      ('b', 14, 2),
      ('c', 2, 12),
      ('d', 14, 12),
      ('e', 26, 2),
    ]);
    expect((page.width, page.height), (38, 22));
  });
  test('reject invalid dimensions', () {
    for (final size in [0, -1]) {
      expect(
        () => layoutIconAtlases([(key: 1, width: size, height: 1)], scale: 1),
        throwsArgumentError,
      );
      expect(
        () => layoutIconAtlases([(key: 1, width: 1, height: size)], scale: 1),
        throwsArgumentError,
      );
    }
  });
}
