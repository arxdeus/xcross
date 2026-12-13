// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

const nativeSplashStoryboard = '''
<document initialViewController="VC"><scenes><scene><objects>
<viewController id="VC"><view key="view" id="V">
<subviews>
<imageView contentMode="scaleToFill" image="LaunchBackground" id="BG"/>
<imageView contentMode="center" image="LaunchImage" id="IV"/>
</subviews>
<color key="backgroundColor" red="1" green="1" blue="1" alpha="1" colorSpace="custom" customColorSpace="sRGB"/>
<constraints>
<constraint firstItem="IV" firstAttribute="leading" secondItem="V" secondAttribute="leading"/>
<constraint firstItem="BG" firstAttribute="bottom" secondItem="V" secondAttribute="bottom"/>
<constraint firstItem="BG" firstAttribute="top" secondItem="V" secondAttribute="top"/>
<constraint firstAttribute="trailing" secondItem="BG" secondAttribute="trailing"/>
<constraint firstAttribute="trailing" secondItem="IV" secondAttribute="trailing"/>
<constraint firstItem="IV" firstAttribute="bottom" secondItem="V" secondAttribute="bottom"/>
<constraint firstItem="BG" firstAttribute="leading" secondItem="V" secondAttribute="leading"/>
<constraint firstItem="IV" firstAttribute="top" secondItem="V" secondAttribute="top"/>
</constraints>
</view></viewController></objects></scene></scenes></document>''';
