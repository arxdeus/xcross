import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/interface_builder/xib_key_table_order.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/binary_plist.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/launch_storyboard_compiler.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/nib_archive.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/storyboardc_templates.dart';
import 'package:xml/xml.dart';

@internal
abstract final class MainStoryboardCompiler {
  static CompiledStoryboard? compile(String xml) {
    try {
      final doc = XmlDocument.parse(xml);
      if (doc.doctypeElement != null) return null;
      final root = doc.rootElement;
      final ids = <String>{};
      String id(XmlElement element, [String key = 'id']) {
        final value = element.getAttribute(key);
        if (value == null ||
            !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(value) ||
            !ids.add(value)) {
          throw const FormatException();
        }
        return value;
      }

      final controller = root.getAttribute('initialViewController');
      final documentChildren = _check(root, 'document', {
        'type': 'com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB',
        'version': '3.0',
        'targetRuntime': 'iOS.CocoaTouch',
        'propertyAccessControl': 'none',
        'useAutolayout': 'YES',
        'useTraitCollections': 'YES',
        'initialViewController': controller,
        'toolsVersion': null,
        'systemVersion': null,
        'colorMatched': null,
      }, root.childElements.length);

      if (root.getAttribute('colorMatched') case final matched?
          when matched != 'YES') {
        return null;
      }

      // Modern Interface Builder documents include design-time device
      // metadata, which does not affect the compiled view hierarchy.
      if (documentChildren.length == 3) {
        _check(documentChildren.removeAt(0), 'device', {
          'id': null,
          'orientation': null,
          'appearance': null,
        });
      }
      if (documentChildren.length != 2) return null;

      final [dependencies, scenes] = documentChildren;
      final dependencyChildren = _check(
        dependencies,
        'dependencies',
        {},
        dependencies.childElements.length,
      );

      // Xcode records the document format as a capability declaration.
      if (dependencyChildren.length == 3) {
        _check(dependencyChildren.removeLast(), 'capability', {
          'name': 'documents saved in the Xcode 8 format',
          'minToolsVersion': '8.0',
        });
      }
      if (dependencyChildren.length != 2) return null;

      final [deployment, plugin] = dependencyChildren;
      _check(deployment, 'deployment', {'identifier': 'iOS'});
      _check(plugin, 'plugIn', {
        'identifier': 'com.apple.InterfaceBuilder.IBCocoaTouchPlugin',
        'version': null,
      });
      final [scene] = _check(scenes, 'scenes', {}, 1);
      final sceneChildren = _check(scene, 'scene', {
        'sceneID': id(scene, 'sceneID'),
      }, scene.childElements.length);

      // The canvas position is used by Interface Builder, not UIKit.
      if (sceneChildren.length == 2) {
        final point = sceneChildren.removeLast();
        _check(point, 'point', {'key': 'canvasLocation', 'x': null, 'y': null});
        if (double.tryParse(point.getAttribute('x') ?? '')?.isFinite != true ||
            double.tryParse(point.getAttribute('y') ?? '')?.isFinite != true) {
          return null;
        }
      }
      if (sceneChildren.length != 1) return null;

      final [objects] = sceneChildren;
      final [vc, responder] = _check(objects, 'objects', {}, 2);
      if (id(vc) != controller) return null;
      final [guides, view] = _check(vc, 'viewController', {
        'id': controller,
        'customClass': 'FlutterViewController',
        'sceneMemberID': 'viewController',
      }, 2);
      _check(responder, 'placeholder', {
        'placeholderIdentifier': 'IBFirstResponder',
        'id': id(responder),
        'sceneMemberID': 'firstResponder',
      });
      final [top, bottom] = _check(guides, 'layoutGuides', {}, 2);
      _check(top, 'viewControllerLayoutGuide', {'type': 'top', 'id': id(top)});
      _check(bottom, 'viewControllerLayoutGuide', {
        'type': 'bottom',
        'id': id(bottom),
      });
      final viewId = id(view);
      final [rect, mask, color] = _check(view, 'view', {
        'key': 'view',
        'contentMode': 'scaleToFill',
        'id': viewId,
      }, 3);
      double number(String key) => double.parse(rect.getAttribute(key) ?? '');
      final width = number('width');
      final height = number('height');
      _check(rect, 'rect', {
        'key': 'frame',
        'x': null,
        'y': null,
        'width': null,
        'height': null,
      });
      if (number('x') != 0 ||
          number('y') != 0 ||
          !width.isFinite ||
          !height.isFinite ||
          width <= 0 ||
          height <= 0) {
        return null;
      }
      _check(mask, 'autoresizingMask', {
        'key': 'autoresizingMask',
        'widthSizable': 'YES',
        'heightSizable': 'YES',
      });
      if (color.getAttribute('customColorSpace') == 'sRGB') {
        _check(color, 'color', {
          'key': 'backgroundColor',
          'red': '1',
          'green': '1',
          'blue': '1',
          'alpha': '1',
          'colorSpace': 'custom',
          'customColorSpace': 'sRGB',
        });
      } else {
        _check(color, 'color', {
          'key': 'backgroundColor',
          'white': '1',
          'alpha': '1',
          'colorSpace': 'custom',
          'customColorSpace': 'calibratedWhite',
        });
      }
      final name = 'UIViewController-$controller';
      final viewName = '$controller-view-$viewId';
      return CompiledStoryboard({
        '$viewName.nib': _view(width, height),
        '$name.nib': _controller(viewName),
        'Info.plist': BinaryPlist.write({
          'UIViewControllerIdentifiersToNibNames': {name: name},
          'UIStoryboardDesignatedEntryPointIdentifier': name,
          'UIStoryboardVersion': 1,
        }),
      });
    } on XmlException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static List<XmlElement> _check(
    XmlElement element,
    String name,
    Map<String, String?> attributes, [
    int count = 0,
  ]) {
    final children = element.childElements.toList();
    if (element.name.qualified != name ||
        children.length != count ||
        element.attributes.any(
          (a) => !attributes.containsKey(a.name.qualified),
        ) ||
        attributes.entries.any(
          (e) => e.value != null && element.getAttribute(e.key) != e.value,
        ) ||
        element.children.any(
          (n) =>
              n is! XmlElement &&
              n is! XmlComment &&
              (n is! XmlText || n.value.trim().isNotEmpty),
        )) {
      throw const FormatException();
    }
    return children;
  }

  static Uint8List _controller(String viewName) {
    NibObject string(String value) =>
        NibObject('NSString', [NibValue.string('NS.bytes', value)]);
    NibValue remap(NibValue value) {
      if (value.type != 10 || value.key == 'UIClassName') return value;
      final index = value.payload! as int;
      return index < 11 ? value : NibValue.ref(value.key, index + 1);
    }

    final graph = <NibObject>[
      for (final (index, object) in controllerObjects.indexed) ...[
        if (index == 11) string('FlutterViewController'),
        if (index == 10)
          string(viewName)
        else
          object.withValues(object.values.map(remap).toList()),
      ],
    ];
    return Uint8List.fromList([..._encode(graph), ...'LNE\x00'.codeUnits]);
  }

  static Uint8List _view(double width, double height) {
    NibValue geometry(String key, List<double> values) {
      final data = ByteData(1 + 8 * values.length)..setUint8(0, 7);
      for (final (i, value) in values.indexed) {
        data.setFloat64(1 + 8 * i, value, Endian.little);
      }
      return NibValue.bytes(key, data.buffer.asUint8List());
    }

    return _encode([
      for (final object in viewWithoutImageObjects)
        if (object.className == 'UIView')
          object.withValues([
            for (final v in object.values)
              switch (v.key) {
                'UIBounds' => geometry(v.key, [0, 0, width, height]),
                'UICenter' => geometry(v.key, [width / 2, height / 2]),
                _ => v,
              },
          ])
        else
          object,
    ]);
  }

  static Uint8List _encode(List<NibObject> graph) {
    final keys = <String>{};
    final visited = <int>{};
    void visit(int index) {
      if (!visited.add(index)) return;
      for (final v in graph[index].values) {
        keys.add(v.key);
        if (v.type == 10) visit(v.payload! as int);
      }
    }

    visit(0);
    return NibArchiveWriter.write(
      graph,
      keyOrder: (_) => XibKeyTableOrder.order(keys.toList()),
    );
  }
}
