// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:image_codec/shared/bitmap_source.dart';
import 'package:image_codec/shared/vector/pdf_image.dart';
import 'package:image_codec/shared/vector/svg_image.dart';
import 'package:image_codec/shared/vector/vector_image.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bom_writer.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/car_index.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/csi_writer.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/packed_image_writer.dart';

/// Thrown when an asset cannot be compiled into `Assets.car`.
@internal
final class AssetsCarException implements Exception {
  const AssetsCarException(this.message);

  final String message;

  @override
  String toString() => 'AssetsCarException: $message';
}

/// Compiles an [AssetCatalog] into a CoreUI `Assets.car`, the way `actool`
/// does, in pure Dart so it runs on any host.
///
/// Supported: color sets (all `Contents.json` color spaces, light/dark,
/// idioms), image sets (any format `package:image` decodes plus HEIC/AVIF,
/// stored as premultiplied BGRA bitmaps; SVG and PDF are rasterized at the
/// slot scale, or at every scale for a single-scale slot, like `actool`
/// without "Preserve Vector Data") and the app icon set named
/// `appIconName` and alternate icon sets, laid out like `actool` (icon
/// images per slot, scale and appearance plus the per-idiom multi-sized
/// image index). Output is
/// deterministic.
@internal
base class AssetsCarWriter {
  const AssetsCarWriter({
    @visibleForTesting
    VectorImage Function(
      Uint8List bytes,
      String path,
      void Function(String warning) onWarning,
    )?
    parseVector,
  }) : _parseVectorOverride = parseVector;

  final VectorImage Function(Uint8List, String, void Function(String))?
  _parseVectorOverride;

  static const _authoringTool =
      '@(#)PROGRAM:CoreThemeDefinition  PROJECT:CoreThemeDefinition-653.4  '
      '[IIO-2784.5.4]';
  static const _mainVersion = '@(#)PROGRAM:CoreUI  PROJECT:CoreUI-975';

  /// The `AssetStorageVersion` of the actool release [_mainVersion] and
  /// [_authoringTool] come from (Xcode 26.6).
  static const _versionString =
      'Xcode 26.6 (17F113) via AssetCatalogSimulatorAgent';
  static const _xrSubtype = 1792;

  Uint8List write(
    AssetCatalog catalog, {
    required Uint8List Function(String path) readFile,
    required String deploymentTarget,
    String? appIconName,
    Iterable<String> alternateAppIconNames = const [],
    Set<AssetIdiom> targetDevices = const {AssetIdiom.iphone, AssetIdiom.ipad},
    void Function(String name, String reason)? onSkipped,
    void Function(String warning)? onWarning,
  }) {
    final platformVersion = deploymentTarget;
    final supportsDeepmap =
        (int.tryParse(platformVersion.split('.').first) ?? 0) >= 12;
    final vectors = <String, VectorImage>{};
    final warned = <String>{};
    void warn(String warning) {
      if (warned.add(warning)) onWarning?.call(warning);
    }

    final iconSources = <String, BitmapSource>{};
    List<Uint8List>? decode(
      String name,
      Iterable<(String, int, int?)> files, {
      bool icon = false,
      int Function(bool fromVector)? flagsFor,
    }) {
      try {
        return [
          for (final (path, scale, pixels) in files)
            _bitmap(
              _parseVectorOverride ?? _parseVector,
              path,
              scale,
              readFile,
              vectors,
              warn,
              deepmap: supportsDeepmap,
              icon: icon,
              iconSources: icon && supportsDeepmap ? iconSources : null,
              pixels: pixels,
              flagsFor: flagsFor,
            ),
        ];
      } on AssetsCarException catch (error) {
        if (onSkipped == null) {
          throw AssetsCarException('asset $name: ${error.message}');
        }
        onSkipped(name, error.message);
        return null;
      }
    }

    final vectorRenditions = <(ImageSetAsset, ImageSetEntry, Uint8List)>[];
    final imageBitmaps =
        Map<ImageSetAsset, List<(ImageSetEntry, int, Uint8List)>>.identity();
    for (final set in catalog.imageSets) {
      if (set.images.isEmpty) continue;
      final slots = _imageSlots(set);
      final mode = switch (set.templateRenderingIntent) {
        TemplateRenderingIntent.original => 0,
        TemplateRenderingIntent.template => 1,
        null => 2,
      };
      final bitmaps = decode(
        set.name,
        [for (final (e, scale) in slots) (e.filePath, scale, null)],
        flagsFor: (fromVector) => CsiWriter.imageFlags(
          fromVector: fromVector,
          renderingMode: mode,
          preservesVector: fromVector && set.preservesVectorRepresentation,
        ),
      );
      if (bitmaps == null) continue;
      imageBitmaps[set] = [
        for (final (i, (e, scale)) in slots.indexed) (e, scale, bitmaps[i]),
      ];
      // actool also stores each vector document once per idiom and
      // appearance: a scale 1 part 42 rendition when the set preserves
      // vector data, else a part 181 rendition without scale.
      final seen = <(AssetIdiom, AssetAppearance)>{};
      for (final e in set.images) {
        final vector = vectors[e.filePath];
        if (vector == null || !seen.add((e.idiom, e.appearance))) continue;
        vectorRenditions.add((
          set,
          e,
          CsiWriter.vector(
            name: e.filePath.split(RegExp(r'[/\\]')).last,
            pdf:
                BitmapSource.extensionOf(e.filePath) == 'pdf' ||
                _isPdf(readFile(e.filePath)),
            document: readFile(e.filePath),
          ),
        ));
      }
    }
    final iconBitmaps = Map<AppIconSetAsset, Map<String, Uint8List>>.identity();
    for (final name in {?appIconName, ...alternateAppIconNames}) {
      final set = catalog.appIconSet(name);
      if (set == null || set.images.isEmpty) continue;
      final files = {for (final e in set.images) e.filePath: e.scale};
      // A vector icon is rasterized at the largest pixel size it fills.
      final pixels = <String, int>{};
      for (final e in set.images) {
        final current = pixels[e.filePath] ?? 0;
        if (e.pixelSize > current) pixels[e.filePath] = e.pixelSize;
      }
      final bitmaps = decode(set.name, [
        for (final MapEntry(:key, :value) in files.entries)
          (key, value, pixels[key]),
      ], icon: true);
      if (bitmaps != null) {
        iconBitmaps[set] = Map.fromIterables(files.keys, bitmaps);
      }
    }
    final iconSets = iconBitmaps.keys.toList();
    // Like actool, sets without any image or color are not compiled and do
    // not take part in identifier assignment. An image set and a color set
    // sharing a name share one facet (actool keeps both renditions and
    // reports the facet as an image).
    final names = <String>{
      for (final set in imageBitmaps.keys) set.name,
      for (final set in catalog.colorSets)
        if (set.colors.isNotEmpty) set.name,
      for (final set in iconSets) set.name,
    }.toList()..sort();
    final identifiers = CarIndex.facetIdentifiers(names);
    final facetParts = <String, int>{};
    final renditions = <(Map<int, int>, Uint8List)>[];
    final appearances = <String, int>{'UIAppearanceAny': 0};

    void add(Map<int, int> attributes, Uint8List csi) {
      final subtype = attributes[CarAttribute.subtype] ?? 0;
      if (!CarIndex.iosSubtypeIndex.containsKey(subtype)) {
        throw AssetsCarException(
          'device subtype $subtype is unknown to CoreUI',
        );
      }
      renditions.add((attributes, csi));
    }

    int appearanceId(AssetAppearance appearance) {
      switch (appearance) {
        case AssetAppearance.any:
          return 0;
        case AssetAppearance.dark:
          appearances['UIAppearanceDark'] = 1;
          return 1;
        case AssetAppearance.light:
          appearances['UIAppearanceLight'] = 4;
          return 4;
        case AssetAppearance.tinted:
          appearances['ISAppearanceTintable'] = 10;
          return 10;
      }
    }

    for (final set in catalog.colorSets) {
      if (set.colors.isEmpty) continue;
      facetParts[set.name] = CarPart.color;
      for (final entry in set.colors) {
        final color = entry.color;
        final gray =
            color.colorSpace == AssetColorSpace.grayGamma22 ||
            color.colorSpace == AssetColorSpace.extendedGray;
        add(
          {
            CarAttribute.appearance: appearanceId(entry.appearance),
            CarAttribute.scale: 1,
            CarAttribute.idiom: _idiom(entry.idiom),
            CarAttribute.identifier: identifiers[set.name]!,
            CarAttribute.element: CarPart.element,
            CarAttribute.part: CarPart.color,
          },
          CsiWriter.color(
            name: set.name,
            colorSpaceId: _colorSpace(color.colorSpace),
            components: gray
                ? [color.red, color.alpha]
                : [color.red, color.green, color.blue, color.alpha],
          ),
        );
      }
    }

    for (final MapEntry(key: set, value: bitmaps) in imageBitmaps.entries) {
      facetParts[set.name] = CarPart.image;
      for (final (entry, scale, csi) in bitmaps) {
        add({
          CarAttribute.appearance: appearanceId(entry.appearance),
          CarAttribute.scale: scale,
          CarAttribute.idiom: _idiom(entry.idiom),
          CarAttribute.identifier: identifiers[set.name]!,
          CarAttribute.element: CarPart.element,
          CarAttribute.part: CarPart.image,
        }, csi);
      }
    }
    for (final (set, entry, csi) in vectorRenditions) {
      final preserve = set.preservesVectorRepresentation;
      add({
        CarAttribute.appearance: appearanceId(entry.appearance),
        if (preserve) CarAttribute.scale: 1,
        CarAttribute.idiom: _idiom(entry.idiom),
        CarAttribute.identifier: identifiers[set.name]!,
        CarAttribute.element: CarPart.element,
        CarAttribute.part: preserve ? CarPart.vectorImage : CarPart.image,
      }, csi);
    }

    final links = PackedImageWriter.pack(
      entries: iconSets.expand((set) => set.images),
      sources: iconSources,
      add: add,
    );
    for (final iconSet in iconSets) {
      facetParts[iconSet.name] = CarPart.iconImage;
      _addIconSet(
        iconSet,
        identifier: identifiers[iconSet.name]!,
        targetDevices: targetDevices,
        bitmaps: iconBitmaps[iconSet]!,
        links: links,
        appearanceId: appearanceId,
        add: add,
      );
    }

    // actool drops every optional attribute no rendition uses.
    final keyFormat = CarIndex.keyFormat([for (final (a, _) in renditions) a]);
    final keyed = [
      for (final (attributes, csi) in renditions)
        (_key(keyFormat, attributes), csi),
    ]..sort((a, b) => _compareBytes(a.$1, b.$1));

    final facets = [
      for (final name in names)
        if (facetParts[name] case final part?)
          (_utf8(name), _facetValue(part, identifiers[name]!)),
    ]..sort((a, b) => _compareBytes(a.$1, b.$1));
    final appearanceEntries = [
      for (final MapEntry(:key, :value) in appearances.entries)
        (
          _utf8(key),
          Uint8List(2)..buffer.asByteData().setUint16(0, value, Endian.little),
        ),
    ]..sort((a, b) => _compareBytes(a.$1, b.$1));

    // The same blocks in the same order as actool.
    final bom = BomWriter();
    bom.addVariable('CARHEADER', bom.addBlock(_carHeader(keyed.length)));
    final renditionTree = bom.openTree();
    final facetTree = bom.openTree();
    final appearanceTree = bom.openTree();
    bom
      ..addVariable('RENDITIONS', renditionTree.tree)
      ..addVariable('FACETKEYS', facetTree.tree)
      ..addVariable('APPEARANCEKEYS', appearanceTree.tree)
      ..fillTree(appearanceTree, appearanceEntries)
      ..fillTree(facetTree, facets)
      ..addVariable('KEYFORMAT', bom.addBlock(_keyFormat(keyFormat)))
      ..fillTree(renditionTree, keyed, bisect: true)
      ..addVariable(
        'EXTENDED_METADATA',
        bom.addBlock(_extendedMetadata(platformVersion)),
      )
      ..addVariable(
        'BITMAPKEYS',
        bom.addInlineTree(_bitmapKeys(keyFormat, renditions)),
      );
    return bom.build();
  }

  /// Adds the renditions `actool` writes for an app icon set: one icon image
  /// per slot (keyed by idiom, scale, appearance and the slot's icon index)
  /// and, per idiom, a multi-sized image listing the point sizes it offers.
  ///
  /// The icon index of a slot is the rank of its point size among all point
  /// sizes of the set. Universal (single-size) slots go to iPhone, and to
  /// iPad when it is a target device.
  static void _addIconSet(
    AppIconSetAsset set, {
    required int identifier,
    required Set<AssetIdiom> targetDevices,
    required Map<String, Uint8List> bitmaps,
    required Map<AppIconEntry, Uint8List> links,
    required int Function(AssetAppearance) appearanceId,
    required void Function(Map<int, int>, Uint8List) add,
  }) {
    // actool reuses the iPhone 60pt@3x icon as a 90pt@2x icon of subtype
    // 1792 (the iPhone XR class display) and ranks 90 among the sizes.
    final xrSource = set.images
        .where(
          (e) =>
              e.idiom == AssetIdiom.iphone &&
              e.size == 60 &&
              e.scale == 3 &&
              e.appearance == AssetAppearance.any,
        )
        .firstOrNull;
    final pointSizes = {
      for (final entry in set.images) entry.size,
      if (xrSource != null) 90.0,
    }.toList()..sort();
    int indexOf(double size) => pointSizes.indexOf(size) + 1;
    final sizesByIdiom = <int, Map<double, int>>{};
    for (final entry in set.images) {
      final idioms = switch (entry.idiom) {
        AssetIdiom.universal => [
          CarIdiom.phone,
          if (targetDevices.contains(AssetIdiom.ipad)) CarIdiom.pad,
        ],
        final idiom => [_idiom(idiom)],
      };
      final bitmap = links[entry] ?? bitmaps[entry.filePath]!;
      for (final idiom in idioms) {
        if (entry.appearance == AssetAppearance.any) {
          sizesByIdiom.putIfAbsent(idiom, () => {})[entry.size] = indexOf(
            entry.size,
          );
        }
        add({
          CarAttribute.appearance: appearanceId(entry.appearance),
          CarAttribute.scale: entry.scale,
          CarAttribute.idiom: idiom,
          CarAttribute.dimension2: indexOf(entry.size),
          CarAttribute.identifier: identifier,
          CarAttribute.element: CarPart.element,
          CarAttribute.part: CarPart.iconImage,
        }, bitmap);
      }
    }
    if (xrSource != null) {
      final index = indexOf(90);
      add({
        CarAttribute.scale: 2,
        CarAttribute.idiom: CarIdiom.phone,
        CarAttribute.subtype: _xrSubtype,
        CarAttribute.dimension2: index,
        CarAttribute.identifier: identifier,
        CarAttribute.element: CarPart.element,
        CarAttribute.part: CarPart.iconImage,
      }, CsiWriter.withScale(bitmaps[xrSource.filePath]!, 2));
      add({
        CarAttribute.scale: 1,
        CarAttribute.idiom: CarIdiom.phone,
        CarAttribute.subtype: _xrSubtype,
        CarAttribute.identifier: identifier,
        CarAttribute.element: CarPart.element,
        CarAttribute.part: CarPart.multisizedImage,
      }, CsiWriter.multisizedImage(name: set.name, sizes: [(90, 90, index)]));
    }
    for (final MapEntry(key: idiom, value: sizes) in sizesByIdiom.entries) {
      final sorted = sizes.entries.toList()
        ..sort((a, b) => a.key.compareTo(b.key));
      add(
        {
          CarAttribute.scale: 1,
          CarAttribute.idiom: idiom,
          CarAttribute.identifier: identifier,
          CarAttribute.element: CarPart.element,
          CarAttribute.part: CarPart.multisizedImage,
        },
        CsiWriter.multisizedImage(
          name: set.name,
          sizes: [
            // actool truncates fractional point sizes (83.5 -> 83).
            for (final MapEntry(key: size, value: index) in sorted)
              (size.truncate(), size.truncate(), index),
          ],
        ),
      );
    }
  }

  /// The (entry, scale) bitmap renditions of [set]. Like `actool`, a
  /// vector slot (single-scale or not) is rasterized from its point size at
  /// every scale of its idiom that no other slot of the same idiom and
  /// appearance provides explicitly.
  static List<(ImageSetEntry, int)> _imageSlots(ImageSetAsset set) {
    final out = <(ImageSetEntry, int)>[];
    final taken = <(AssetIdiom, AssetAppearance, int)>{};
    for (final e in set.images) {
      if (e.singleScale && _isVectorPath(e.filePath)) continue;
      if (taken.add((e.idiom, e.appearance, e.scale))) out.add((e, e.scale));
    }
    for (final e in set.images) {
      if (!_isVectorPath(e.filePath)) continue;
      for (final scale in _vectorScales(e.idiom)) {
        if (taken.add((e.idiom, e.appearance, scale))) out.add((e, scale));
      }
    }
    return out;
  }

  /// Scales `actool` rasterizes a vector slot at. Checked with actool for
  /// iphoneos (universal, iphone, ipad, car: 1x 2x 3x) and macosx (mac:
  /// 1x 2x). watch, tv and vision could not be checked (no simulator
  /// runtimes on the reference machine); this writer only targets iOS, so
  /// they keep the iOS scales.
  static List<int> _vectorScales(AssetIdiom idiom) => switch (idiom) {
    AssetIdiom.mac => const [1, 2],
    _ => const [1, 2, 3],
  };

  static bool _isVectorPath(String path) {
    final ext = BitmapSource.extensionOf(path);
    return ext == 'svg' || ext == 'svgz' || ext == 'pdf';
  }

  /// Sniffs a vector document: `%PDF` or an XML/SVG root.
  static bool _isVector(Uint8List bytes, String path) {
    if (_isVectorPath(path)) return true;
    if (_isPdf(bytes)) return true;
    final head = String.fromCharCodes(
      bytes.sublist(0, bytes.length < 256 ? bytes.length : 256),
    ).trimLeft();
    return head.startsWith('<svg') ||
        (head.startsWith('<?xml') && head.contains('<svg'));
  }

  static bool _isPdf(Uint8List bytes) =>
      bytes.length >= 5 && String.fromCharCodes(bytes, 0, 5) == '%PDF-';

  static VectorImage _parseVector(
    Uint8List bytes,
    String path,
    void Function(String) warn,
  ) {
    if (_isPdf(bytes) || BitmapSource.extensionOf(path) == 'pdf') {
      return PdfImage.parse(bytes, path, onWarning: warn);
    }
    return SvgImage.parse(bytes, path, onWarning: warn);
  }

  static Uint8List _bitmap(
    VectorImage Function(Uint8List, String, void Function(String)) parseVector,
    String path,
    int scale,
    Uint8List Function(String path) readFile,
    Map<String, VectorImage> vectors,
    void Function(String) warn, {
    required bool deepmap,
    bool icon = false,
    Map<String, BitmapSource>? iconSources,
    int? pixels,
    int Function(bool fromVector)? flagsFor,
  }) {
    BitmapSource raster(VectorImage vector) {
      final edge = vector.width > vector.height ? vector.width : vector.height;
      return vector.rasterize(
        pixels != null && edge > 0 ? pixels / edge : scale.toDouble(),
      );
    }

    final BitmapSource source;
    try {
      final cached = vectors[path];
      if (cached != null) {
        source = raster(cached);
      } else {
        final bytes = readFile(path);
        if (_isVector(bytes, path)) {
          final vector = vectors[path] = parseVector(bytes, path, warn);
          source = raster(vector);
        } else {
          source = BitmapSource.decode(bytes, path, onWarning: warn);
        }
      }
    } on FormatException catch (error) {
      throw AssetsCarException(error.message);
    } on Object catch (error) {
      throw AssetsCarException('cannot read image $path: $error');
    }
    if (source.width <= 256 &&
        source.height <= 256 &&
        !vectors.containsKey(path)) {
      iconSources?[path] = source;
    }
    final fileName = path.split(RegExp(r'[/\\]')).last;
    return CsiWriter.image(
      name: fileName,
      width: source.width,
      height: source.height,
      scale: scale,
      opaque: source.opaque,
      bgra: source.bgra,
      deepmap: deepmap && !icon && !vectors.containsKey(path),
      icon: icon,
      flags: flagsFor?.call(vectors.containsKey(path)),
    );
  }

  static int _idiom(AssetIdiom idiom) => switch (idiom) {
    AssetIdiom.universal => CarIdiom.universal,
    AssetIdiom.iphone => CarIdiom.phone,
    AssetIdiom.ipad => CarIdiom.pad,
    AssetIdiom.iosMarketing => CarIdiom.marketing,
    AssetIdiom.car => CarIdiom.car,
    AssetIdiom.watch => CarIdiom.watch,
    AssetIdiom.tv => CarIdiom.tv,
    AssetIdiom.mac => CarIdiom.mac,
    AssetIdiom.vision => CarIdiom.vision,
  };

  static int _colorSpace(AssetColorSpace space) => switch (space) {
    AssetColorSpace.srgb => 1,
    AssetColorSpace.grayGamma22 => 2,
    AssetColorSpace.displayP3 => 3,
    AssetColorSpace.extendedSrgb => 4,
    AssetColorSpace.extendedLinearSrgb => 5,
    AssetColorSpace.extendedGray => 6,
  };

  static Uint8List _facetValue(int part, int identifier) {
    final data = ByteData(18)
      ..setUint16(0, 0, Endian.little) // hot spot x
      ..setUint16(2, 0, Endian.little) // hot spot y
      ..setUint16(4, 3, Endian.little)
      ..setUint16(6, CarAttribute.element, Endian.little)
      ..setUint16(8, CarPart.element, Endian.little)
      ..setUint16(10, CarAttribute.part, Endian.little)
      ..setUint16(12, part, Endian.little)
      ..setUint16(14, CarAttribute.identifier, Endian.little)
      ..setUint16(16, identifier, Endian.little);
    return data.buffer.asUint8List();
  }

  static Uint8List _carHeader(int renditionCount) {
    final header = Uint8List(436);
    header.setRange(0, 4, 'RATC'.codeUnits);
    final data = ByteData.sublistView(header)
      ..setUint32(4, 975, Endian.little) // CoreUI version
      ..setUint32(8, 17, Endian.little) // storage version
      ..setUint32(12, 0, Endian.little) // timestamp (deterministic)
      ..setUint32(16, renditionCount, Endian.little);
    header
      ..setRange(20, 20 + _mainVersion.length, _mainVersion.codeUnits)
      ..setRange(148, 148 + _versionString.length, _versionString.codeUnits);
    data
      ..setUint32(424, 2, Endian.little) // schema version
      ..setUint32(428, 1, Endian.little) // color space: sRGB
      ..setUint32(432, 2, Endian.little); // key semantics
    return header;
  }

  /// The rendition key of [attributes] in [format]: one little-endian u16
  /// per attribute.
  static Uint8List _key(List<int> format, Map<int, int> attributes) {
    final key = ByteData(format.length * 2);
    for (final (i, attribute) in format.indexed) {
      key.setUint16(i * 2, attributes[attribute] ?? 0, Endian.little);
    }
    return key.buffer.asUint8List();
  }

  /// One `BITMAPKEYS` entry per facet identifier, sorted by identifier.
  static List<(int, Uint8List)> _bitmapKeys(
    List<int> format,
    List<(Map<int, int>, Uint8List)> renditions,
  ) {
    final byIdentifier = <int, List<Map<int, int>>>{};
    for (final (attributes, _) in renditions) {
      final identifier = attributes[CarAttribute.identifier] ?? 0;
      if (identifier != 0) {
        byIdentifier.putIfAbsent(identifier, () => []).add(attributes);
      }
    }
    return [
      for (final identifier in byIdentifier.keys.toList()..sort())
        (identifier, CarIndex.bitmapKey(format, byIdentifier[identifier]!)),
    ];
  }

  static Uint8List _keyFormat(List<int> format) {
    final data = ByteData(12 + format.length * 4);
    data
      ..setUint32(0, 0x6B666D74, Endian.little) // 'kfmt'
      ..setUint32(4, 0, Endian.little)
      ..setUint32(8, format.length, Endian.little);
    for (final (i, attribute) in format.indexed) {
      data.setUint32(12 + i * 4, attribute, Endian.little);
    }
    return data.buffer.asUint8List();
  }

  static Uint8List _extendedMetadata(String version) {
    final meta = Uint8List(1028);
    meta.setRange(0, 4, 'META'.codeUnits);
    meta
      ..setRange(260, 260 + version.length, version.codeUnits)
      ..setRange(516, 519, 'ios'.codeUnits)
      ..setRange(772, 772 + _authoringTool.length, _authoringTool.codeUnits);
    return meta;
  }

  static Uint8List _utf8(String value) => utf8.encode(value);

  static int _compareBytes(Uint8List a, Uint8List b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      if (a[i] != b[i]) return a[i] - b[i];
    }
    return a.length - b.length;
  }
}
