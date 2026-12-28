// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// ignore_for_file: missing_whitespace_between_adjacent_strings

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/launch_screen/launch_storyboard_reader.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/launch_storyboard_compiler.dart';

const _guides =
    '<layoutGuides>'
    '<viewControllerLayoutGuide type="top" id="Ydg-fD-yQy"/>'
    '<viewControllerLayoutGuide type="bottom" id="xbc-2k-c8Z"/>'
    '</layoutGuides>';
const _image =
    '<imageView opaque="NO" clipsSubviews="YES" multipleTouchEnabled="YES" '
    'contentMode="center" image="LaunchImage" '
    'translatesAutoresizingMaskIntoConstraints="NO" id="YRO-k0-Ey4">'
    '</imageView>';
const _color =
    '<color key="backgroundColor" red="1" green="1" blue="1" alpha="1" '
    'colorSpace="custom" customColorSpace="sRGB"/>';
const _constraints =
    '<constraints>'
    '<constraint firstItem="YRO-k0-Ey4" firstAttribute="centerX" '
    'secondItem="Ze5-6b-2t3" secondAttribute="centerX" id="1a2-6s-vTC"/>'
    '<constraint firstItem="YRO-k0-Ey4" firstAttribute="centerY" '
    'secondItem="Ze5-6b-2t3" secondAttribute="centerY" id="4X2-HB-R7a"/>'
    '</constraints>';

/// Flutter's default launch storyboard with its variable parts replaced.
String _storyboard({
  String attributes = 'colorMatched="YES"',
  String device = '',
  String controllerId = '01J-lp-oVM',
  String viewId = 'Ze5-6b-2t3',
  String guides = _guides,
  String image = _image,
  String color = _color,
  String constraints = _constraints,
  String resources = '',
}) =>
    '''
<document type="com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB" version="3.0" toolsVersion="12121" systemVersion="16G29" targetRuntime="iOS.CocoaTouch" propertyAccessControl="none" useAutolayout="YES" launchScreen="YES" $attributes initialViewController="01J-lp-oVM">
  $device
  <dependencies>
    <deployment identifier="iOS"/>
    <plugIn identifier="com.apple.InterfaceBuilder.IBCocoaTouchPlugin" version="12089"/>
  </dependencies>
  <scenes>
    <scene sceneID="EHf-IW-A2E">
      <objects>
        <viewController id="01J-lp-oVM" sceneMemberID="viewController">
          $guides
          <view key="view" contentMode="scaleToFill" id="Ze5-6b-2t3">
            <autoresizingMask key="autoresizingMask" widthSizable="YES" heightSizable="YES"/>
            <subviews>$image</subviews>
            $color
            $constraints
          </view>
        </viewController>
        <placeholder placeholderIdentifier="IBFirstResponder" id="iYj-Kq-Ea1" userLabel="First Responder" sceneMemberID="firstResponder"/>
      </objects>
      <point key="canvasLocation" x="53" y="375"/>
    </scene>
  </scenes>
  <resources>
    $resources
    <image name="LaunchImage" width="168" height="185"/>
  </resources>
</document>'''
        .replaceAll('01J-lp-oVM', controllerId)
        .replaceAll('Ze5-6b-2t3', viewId);

/// SHA-256 over the files of the `.storyboardc` in name order.
String _digest(String storyboard, {String deploymentTarget = '13.0'}) {
  final files = LaunchStoryboardCompiler.compile(
    LaunchStoryboardReader.read(storyboard)!,
    deploymentTarget: deploymentTarget,
  )!.files;
  return sha256.convert([
    for (final name in files.keys.toList()..sort()) ...files[name]!,
  ]).toString();
}

/// Every digest is of the output of `xcrun ibtool --compile` (Xcode 26.6)
/// for the same document and `--minimum-deployment-target`.
void main() {
  const modern =
      'colorMatched="YES" useTraitCollections="YES" useSafeAreas="YES"';
  const safeArea = '<viewLayoutGuide key="safeArea" id="Bcu-3y-fUS"/>';
  const iPhone11 = '<device id="retina6_1" orientation="portrait"/>';

  final cases = <String, (String, String)>{
    'Flutter default': (
      _storyboard(),
      'ac4a0782498148fc9b28aa2be48591a3ddab8eadfbb62314ddc683a59b245f96',
    ),
    'color components with more than ten digits': (
      _storyboard(
        color:
            '<color key="backgroundColor" red="0.12941176470588237" '
            'green="0.58823529411764708" blue="0.95294117647058818" alpha="1" '
            'colorSpace="custom" customColorSpace="sRGB"/>',
      ),
      'cd3ec139f9268aa852c094f63aaee4d58210090645b511d27b601c4936731d69',
    ),
    'calibrated gray': (
      _storyboard(
        color:
            '<color key="backgroundColor" white="0.5" alpha="1" '
            'colorSpace="calibratedWhite"/>',
      ),
      'e52828fde2749752cccffdbb5040172ce9b7cf48f49dc46a5f277822de456b6e',
    ),
    'calibrated gray without colorMatched': (
      _storyboard(
        attributes: '',
        color:
            '<color key="backgroundColor" white="0.5" alpha="1" '
            'colorSpace="custom" customColorSpace="calibratedWhite"/>',
      ),
      '268112978a5e84a43453bd93a5db71e2a7a2c589ad57978a7244154a0b0dd8d3',
    ),
    'system color': (
      _storyboard(
        color:
            '<color key="backgroundColor" '
            'systemColor="systemBackgroundColor"/>',
        resources:
            '<systemColor name="systemBackgroundColor"><color white="1" '
            'alpha="1" colorSpace="custom" '
            'customColorSpace="genericGamma22GrayColorSpace"/></systemColor>',
      ),
      '9fbc2a328836a37ab872e73ec9fea60173ae37801624b13b9cd6944ff3e85439',
    ),
    'simulated device': (
      _storyboard(device: iPhone11),
      'b61f62d18879d20e7f1fd5617fe3448cb028dabad5e876cdb5e611689d230fe3',
    ),
    'other object ids': (
      _storyboard(controllerId: 'abc-de-fgh', viewId: 'xyz-12-345'),
      '0f8029b6cb36160813b862f531f4e9746d0c4e2eca6b258444b2195882361b73',
    ),
    'image frame': (
      _storyboard(
        image: _image.replaceFirst(
          '</imageView>',
          '<rect key="frame" x="103" y="241" width="168" height="185"/>'
              '</imageView>',
        ),
      ),
      '127ced791ad5be932a0ef1f567403b1ba013109b2304daf5cd5b91d03d93335e',
    ),
    'constraint constant': (
      _storyboard(
        constraints: _constraints.replaceFirst(
          'secondAttribute="centerY"',
          'secondAttribute="centerY" constant="-20.5"',
        ),
      ),
      '1592c65be88e20605b6957e475378e68c1062e411380d59a860c8a64126d647c',
    ),
    'safe area, traits and nested constraints': (
      _storyboard(
        attributes: modern,
        device: iPhone11,
        guides: '',
        image: _image.replaceFirst(
          '</imageView>',
          '<constraints>'
              '<constraint firstAttribute="width" constant="200" '
              'id="n01-aa-aaa"/>'
              '<constraint firstAttribute="height" constant="120" '
              'id="n02-aa-aaa"/></constraints></imageView>',
        ),
        constraints: '$safeArea$_constraints',
      ),
      'ad5fc0d2bcf4bb10df9f2df4a8433eff75a575dac3fe2dd829c2635bb3a6437c',
    ),
  };
  for (final MapEntry(key: name, value: (storyboard, digest))
      in cases.entries) {
    test('byte identical to ibtool: $name', () {
      expect(_digest(storyboard), digest);
    });
  }

  test('byte identical to ibtool: root view frame from iOS 17 on', () {
    const digest =
        'b38809eec2f34bc36311a84abead401be586efad40d6b2f641bb495433e4285c';
    expect(_digest(_storyboard(), deploymentTarget: '17.0'), digest);
    expect(_digest(_storyboard(), deploymentTarget: '16.4'), isNot(digest));
  });

  test('a controller the compiler cannot reproduce still compiles', () {
    final storyboard = _storyboard().replaceFirst(
      '<viewController ',
      '<viewController customClass="Launch" ',
    );
    expect(
      LaunchStoryboardCompiler.compile(
        LaunchStoryboardReader.read(storyboard)!,
      )!.files,
      hasLength(3),
    );
  });
}
