# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import os
import plistlib
import struct
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, os.path.dirname(__file__))
import ios_bundle_check as c


def png(w, h):
    return b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR" + struct.pack(">II", w, h) + b"\x08\x06\0\0\0"


def macho(ents):
    xml = plistlib.dumps(ents)
    ent = struct.pack(">II", 0xFADE7171, len(xml) + 8) + xml
    sb_len = 12 + 8 + len(ent)
    sb = struct.pack(">III", 0xFADE0CC0, sb_len, 1) + struct.pack(">II", 5, 20) + ent
    header = struct.pack("<IiiIII", 0xFEEDFACF, 0x0100000C, 0, 2, 1, 16) + b"\0" * 8
    lc = struct.pack("<IIII", 0x1D, 16, 32 + 16, len(sb))
    return header + lc + sb


INFO = {
    "CFBundleExecutable": "Runner",
    "CFBundleIcons": {"CFBundlePrimaryIcon": {
        "CFBundleIconFiles": ["AppIcon60x60"], "CFBundleIconName": "AppIcon"}},
    "CFBundleIcons~ipad": {"CFBundlePrimaryIcon": {
        "CFBundleIconFiles": ["AppIcon60x60", "AppIcon76x76"],
        "CFBundleIconName": "AppIcon"}},
    "UILaunchScreen": {"UIImageName": "LaunchImage", "UIColorName": "LaunchBg"},
}
ENTS = {"aps-environment": "development",
        "com.apple.developer.associated-domains": ["applinks:example.com"]}


def files(info=INFO, car=b"BOMStore....", ents=ENTS):
    return {
        "Info.plist": plistlib.dumps(info),
        "Assets.car": car,
        "AppIcon60x60@2x.png": png(120, 120),
        "AppIcon76x76@2x~ipad.png": png(152, 152),
        "Runner": macho(ents),
    }


class T(unittest.TestCase):
    def app(self, fs):
        d = tempfile.mkdtemp()
        for n, v in fs.items():
            path = os.path.join(d, *n.split("/"))
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "wb") as f:
                f.write(v)
        return d

    def run_check(self, p):
        return c.check(p, ["aps-environment", "com.apple.developer.associated-domains"],
                       "LaunchImage", "AppIcon", True)[0]

    def test_ok_app_and_ipa(self):
        d = self.app(files())
        self.assertEqual(self.run_check(d), [])
        z = os.path.join(tempfile.mkdtemp(), "a.ipa")
        with zipfile.ZipFile(z, "w") as zf:
            for n, v in files().items():
                zf.writestr("Payload/Runner.app/" + n, v)
        self.assertEqual(self.run_check(z), [])

    def test_native_compiled_launch_storyboard(self):
        info = {k: v for k, v in INFO.items() if k != "UILaunchScreen"}
        info["UILaunchStoryboardName"] = "LaunchScreen"
        fs = files(info)
        sbc = "Base.lproj/LaunchScreen.storyboardc/"
        fs[sbc + "Info.plist"] = b"bplist00"
        fs[sbc + "UIViewController-01J-lp-oVM.nib"] = b"NIBArchive"
        self.assertEqual(self.run_check(self.app(fs)), [])
        del fs[sbc + "UIViewController-01J-lp-oVM.nib"]
        text = "\n".join(self.run_check(self.app(fs)))
        self.assertIn("incomplete", text)

    def test_failures(self):
        info = dict(INFO, XCrossEntitlements={}, UILaunchStoryboardName="LaunchScreen")
        fs = files(info, car=b"nope", ents={"aps-environment": "x"})
        del fs["AppIcon76x76@2x~ipad.png"]
        text = "\n".join(self.run_check(self.app(fs)))
        for s in ("BOM", "~ipad", "XCrossEntitlements",
                  "UILaunchStoryboardName", "associated-domains"):
            self.assertIn(s, text)

    def test_tool_names(self):
        fs = files()
        fs["strings.bin"] = b"\0maxCrossAxisExtent\0"
        self.assertEqual(c.check(self.app(fs), no_tool_names=True)[0], [])
        fs["Frameworks/XcrossDeps.framework/XcrossDeps"] = b"\0/build/xcross-ios/a.o\0"
        errors = "\n".join(c.check(self.app(fs), no_tool_names=True)[0])
        self.assertIn("file name mentions xcross", errors)
        self.assertIn("/build/xcross-ios/a.o", errors)

    def test_project_names(self):
        fs = files()
        fs["lib_xcross_test.txt"] = b"\0lib_xcross_test lib-xcross-test\0"
        fs["Frameworks/App.framework/App"] = b"\0xcross\0"

        def names(own):
            return c.tool_names(c.Bundle(self.app(fs)), own)

        self.assertEqual(len(names([])), 3)
        self.assertEqual(names(["xcross_test"]), [])
        fs["Runner"] = b"\0/home/me/.cache/xcross/swiftpm/a.m\0"
        self.assertIn(".cache/xcross", names(["xcross_test"])[0])

    def test_launch_screen_fallback_failures(self):
        info = dict(INFO, UILaunchScreen={"UIImageName": "Other"})
        text = "\n".join(self.run_check(self.app(files(info))))
        for s in ("UIColorName", "UIImageName"):
            self.assertIn(s, text)

    def test_resource_bundles(self):
        fs = files()
        fs["Pkg_T.bundle/Info.plist"] = plistlib.dumps(
            {"CFBundlePackageType": "BNDL", "CFBundleIdentifier": "pkg.T.resources"})
        fs["Pkg_T.bundle/PrivacyInfo.xcprivacy"] = b"<plist/>"
        fs["Bare.bundle/PrivacyInfo.xcprivacy"] = b"<plist/>"
        d = self.app(fs)
        os.symlink("../../WebImage/PrivacyInfo.xcprivacy",
                   os.path.join(d, "Pkg_T.bundle", "Escaping.xcprivacy"))
        errors, _ = c.check(d, expect_bundle_files=[
            "Pkg_T.bundle/PrivacyInfo.xcprivacy", "Gone_T.bundle/PrivacyInfo.xcprivacy"])
        text = "\n".join(errors)
        self.assertIn("Bare.bundle has no Info.plist", text)
        self.assertIn("links outside its bundle", text)
        self.assertIn("missing Gone_T.bundle/PrivacyInfo.xcprivacy", text)
        self.assertNotIn("Pkg_T.bundle has no Info.plist", text)

    def ib_app(self, extra):
        fs = files()
        fs["P_T.bundle/Info.plist"] = plistlib.dumps(
            {"CFBundlePackageType": "BNDL", "CFBundleIdentifier": "p.T"})
        fs.update(extra)
        return fs

    def test_expect_lf(self):
        fs = self.ib_app({
            "P_T.bundle/en.lproj/A.strings": b'"a" = "b";\r\n',
            "P_T.bundle/PrivacyInfo.xcprivacy": b"<plist/>\n",
        })
        d = self.app(fs)
        text = "\n".join(c.check(d, expect_lf=[
            "P_T.bundle/en.lproj/A.strings",
            "P_T.bundle/PrivacyInfo.xcprivacy",
            "P_T.bundle/Missing.strings"])[0])
        self.assertIn("A.strings has CRLF line endings", text)
        self.assertNotIn("PrivacyInfo.xcprivacy has CRLF", text)
        self.assertNotIn("Missing.strings", text)

    def test_ib_sources_and_nibs(self):
        fs = self.ib_app({
            "P_T.bundle/A.nib": b"NIBArchive\x01\x00",
            "P_T.bundle/B.xib": b"<xml/>",
            "P_T.bundle/C.storyboard": b"<xml/>",
            "P_T.bundle/Bad.nib": b"junk",
            "P_T.bundle/Empty.nib": b"",
            "P_T.bundle/Dir.nib/runtime.nib": b"x",
            "P_T.bundle/BadDir.nib/other": b"x",
        })
        d = self.app(fs)
        text = "\n".join(c.check(d, no_ib_sources=True)[0])
        self.assertIn("B.xib is uncompiled", text)
        self.assertIn("C.storyboard is uncompiled", text)
        self.assertIn("Bad.nib lacks the NIBArchive magic", text)
        self.assertIn("Empty.nib is empty", text)
        self.assertIn("BadDir.nib has no runtime.nib", text)
        self.assertNotIn("A.nib", text)
        self.assertNotIn("Dir.nib/", text.replace("BadDir.nib", ""))
        # opt-in: without the flag the xib is tolerated
        self.assertNotIn("uncompiled", "\n".join(c.check(d)[0]))

    def test_ib_checks_in_ipa(self):
        fs = self.ib_app({"P_T.bundle/A.nib": b"NIBArchive\x01",
                          "P_T.bundle/B.xib": b"<xml/>"})
        z = os.path.join(tempfile.mkdtemp(), "a.ipa")
        with zipfile.ZipFile(z, "w") as zf:
            for n, v in fs.items():
                zf.writestr("Payload/Runner.app/" + n, v)
        errors, _ = c.check(z, no_ib_sources=True)
        self.assertEqual([e for e in errors if "Interface Builder" in e],
                         ["P_T.bundle/B.xib is uncompiled Interface Builder source"])

    def both(self, fs):
        d = self.app(fs)
        z = os.path.join(tempfile.mkdtemp(), "a.ipa")
        with zipfile.ZipFile(z, "w") as zf:
            for n, v in fs.items():
                zf.writestr("Payload/Runner.app/" + n, v)
        return d, z

    def test_loose_dylib_family_and_framework_files(self):
        fw = {"Frameworks/A.framework/Info.plist": plistlib.dumps(
                  {"CFBundlePackageType": "FMWK", "CFBundleExecutable": "A"}),
              "Frameworks/A.framework/A": b"\xcf\xfa\xed\xfe" + b"\0" * 8,
              "Frameworks/A.framework/PrivacyInfo.xcprivacy": b"x"}
        good = dict(files(dict(INFO, UIDeviceFamily=[1, 2])), **fw)
        bad = dict(files(dict(INFO, UIDeviceFamily=[1])), **fw)
        bad["Frameworks/libx.dylib"] = b"x"
        bad["Frameworks/A.framework/PrivacyInfo.xcprivacy"] = b""
        kw = dict(no_loose_dylibs=True, expect_device_family=[1, 2],
                  expect_framework_file=["Frameworks/A.framework/PrivacyInfo.xcprivacy",
                                         "Frameworks/B.framework/PrivacyInfo.xcprivacy"])
        for g, b_ in zip(self.both(good), self.both(bad)):
            ge = c.check(g, **kw)[0]
            self.assertEqual(ge, ["missing Frameworks/B.framework/PrivacyInfo.xcprivacy"])
            text = "\n".join(c.check(b_, **kw)[0])
            self.assertIn("libx.dylib is a loose dylib", text)
            self.assertIn("UIDeviceFamily [1] != [1, 2]", text)
            self.assertIn("A.framework/PrivacyInfo.xcprivacy is empty", text)

    def test_framework_structure(self):
        fs = dict(files())
        fs["Frameworks/A.framework/Info.plist"] = plistlib.dumps(
            {"CFBundlePackageType": "APPL", "CFBundleExecutable": "A"})
        fs["Frameworks/A.framework/A"] = b"notmacho"
        fs["Frameworks/B.framework/B"] = b"\xca\xfe\xba\xbe"
        for p in self.both(fs):
            text = "\n".join(c.check(p)[0])
            self.assertIn("A.framework Info.plist is not an FMWK", text)
            self.assertIn("A.framework/A is not a Mach-O", text)
            self.assertIn("B.framework/Info.plist unreadable", text)

    def test_framework_string_pool_alignment(self):
        def dylib(stroff):
            header = struct.pack("<IiiIII", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24) + b"\0" * 8
            symtab = struct.pack("<IIIIII", 0x2, 24, 0, 0, stroff, 16)
            return header + symtab
        fs = dict(files())
        for name, stroff in (("Bad", 0x21C), ("Good", 0x220)):
            fs[f"Frameworks/{name}.framework/Info.plist"] = plistlib.dumps(
                {"CFBundlePackageType": "FMWK", "CFBundleExecutable": name})
            fs[f"Frameworks/{name}.framework/{name}"] = dylib(stroff)
        fat = struct.pack(">II", 0xCAFEBABE, 1) + struct.pack(">IiIII", 0x0100000C, 0, 64, 56, 14)
        fat += b"\0" * (64 - len(fat)) + dylib(0x21C)
        fs["Frameworks/Fat.framework/Info.plist"] = plistlib.dumps(
            {"CFBundlePackageType": "FMWK", "CFBundleExecutable": "Fat"})
        fs["Frameworks/Fat.framework/Fat"] = fat
        for p in self.both(fs):
            text = "\n".join(c.check(p)[0])
            self.assertIn("Bad.framework/Bad: LINKEDIT string pool at 0x21c", text)
            self.assertIn("Fat.framework/Fat: LINKEDIT string pool at 0x21c", text)
            self.assertNotIn("Good.framework", text)

    def test_add_entitlements(self):
        d = tempfile.mkdtemp()
        os.makedirs(os.path.join(d, "Runner"))
        os.makedirs(os.path.join(d, "Runner.xcodeproj"))
        pbx = os.path.join(d, "Runner.xcodeproj", "project.pbxproj")
        with open(pbx, "w") as f:
            f.write("\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = a.b;\n\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = a.b.RunnerTests;\n")
        c.add_entitlements(d)
        with open(pbx) as f:
            self.assertEqual(f.read().count("CODE_SIGN_ENTITLEMENTS"), 1)



SCENE = {"UIApplicationSceneManifest": {"UISceneConfigurations": {
    "UIWindowSceneSessionRoleApplication": [{
        "UISceneClassName": "UIWindowScene",
        "UISceneConfigurationName": "Default Configuration",
        "UISceneDelegateClassName": "RunnerSceneDelegate"}]}}}


class SceneT(unittest.TestCase):
    app = T.app

    def scene_fs(self, info=None, exe_extra=b"\0RunnerSceneDelegate\0"):
        fs = files(dict(INFO, **(SCENE if info is None else info)))
        fs["Runner"] += exe_extra
        return fs

    def errs(self, p, cls="RunnerSceneDelegate"):
        return c.check(p, expect_scene_delegate=cls, no_main_storyboard=True)[0]

    def role(self, **kw):
        entry = dict(SCENE["UIApplicationSceneManifest"]["UISceneConfigurations"]
                     ["UIWindowSceneSessionRoleApplication"][0], **kw)
        return {"UIApplicationSceneManifest": {"UISceneConfigurations": {
            "UIWindowSceneSessionRoleApplication": [entry]}}}

    def test_ok_app_and_ipa(self):
        self.assertEqual(self.errs(self.app(self.scene_fs())), [])
        z = os.path.join(tempfile.mkdtemp(), "a.ipa")
        with zipfile.ZipFile(z, "w") as zf:
            for n, v in self.scene_fs().items():
                zf.writestr("Payload/Runner.app/" + n, v)
        self.assertEqual(self.errs(z), [])
        z2 = os.path.join(tempfile.mkdtemp(), "b.ipa")
        with zipfile.ZipFile(z2, "w") as zf:
            for n, v in self.scene_fs(exe_extra=b"").items():
                zf.writestr("Payload/Runner.app/" + n, v)
        self.assertIn("not found", " ".join(self.errs(z2)))

    def test_allow_missing_assets_car(self):
        fs = self.scene_fs()
        fs.pop("Assets.car", None)
        p = self.app(fs)
        self.assertIn("missing Assets.car", self.errs(p))
        self.assertEqual(c.check(p, expect_scene_delegate="RunnerSceneDelegate",
                                 no_main_storyboard=True,
                                 allow_missing_assets_car=True)[0], [])

    def test_binary_plist(self):
        fs = self.scene_fs()
        fs["Info.plist"] = plistlib.dumps(plistlib.loads(fs["Info.plist"]),
                                          fmt=plistlib.FMT_BINARY)
        self.assertEqual(self.errs(self.app(fs)), [])

    def test_missing_manifest(self):
        e = self.errs(self.app(self.scene_fs(info={})))
        self.assertIn("UIApplicationSceneManifest", " ".join(e))

    def test_empty_role(self):
        info = {"UIApplicationSceneManifest": {"UISceneConfigurations": {
            "UIWindowSceneSessionRoleApplication": []}}}
        self.assertIn("non-empty", " ".join(self.errs(self.app(self.scene_fs(info)))))

    def test_wrong_class(self):
        e = self.errs(self.app(self.scene_fs()), cls="SceneDelegate")
        self.assertIn("UISceneDelegateClassName", " ".join(e))

    def test_project_runner_scene(self):
        args = ["--expect-scene-delegate", "Runner.SceneDelegate",
                "--expect-scene-storyboard", "Main"]
        info = self.role(UISceneDelegateClassName="Runner.SceneDelegate",
                         UISceneStoryboardFile="Main")
        fs = self.scene_fs(info, b"\0_TtC6Runner13SceneDelegate\0")
        fs["Base.lproj/Main.storyboardc/Info.plist"] = b"plist"
        self.assertEqual(c.main([self.app(fs), *args]), 1)
        fs["Base.lproj/Main.storyboardc/Scene.nib"] = b"nib"
        self.assertEqual(c.main([self.app(fs), *args]), 0)
        self.assertEqual(c.main([self.app(fs), *args[:-1], "Other"]), 1)
        fs["Runner"] = b"SceneDelegate\0_TtC5Other13SceneDelegate\0"
        self.assertEqual(c.main([self.app(fs), *args]), 1)

    def test_module_prefixed_class(self):
        info = self.role(UISceneDelegateClassName="Runner.RunnerSceneDelegate")
        e = self.errs(self.app(self.scene_fs(info)))
        self.assertIn("Runner.RunnerSceneDelegate", " ".join(e))

    def test_wrong_scene_class(self):
        info = self.role(UISceneClassName="UIScene")
        self.assertIn("UISceneClassName", " ".join(self.errs(self.app(self.scene_fs(info)))))

    def test_storyboard_in_role(self):
        info = self.role(UISceneStoryboardFile="Main")
        self.assertIn("UISceneStoryboardFile", " ".join(self.errs(self.app(self.scene_fs(info)))))

    def test_class_missing_from_binary(self):
        e = self.errs(self.app(self.scene_fs(exe_extra=b"RunnerSceneDelegateX\0")))
        self.assertIn("not found in Runner", " ".join(e))
        info = self.role(UISceneDelegateClassName="SceneDelegate")
        for extra, found in ((b"\0FlutterSceneDelegate\0", False),
                             (b"\0SceneDelegate\0", True),
                             (b"_OBJC_CLASS_$_SceneDelegate\0", True)):
            e = self.errs(self.app(self.scene_fs(info, extra)), cls="SceneDelegate")
            self.assertEqual(e == [], found, (extra, e))

    def test_main_storyboard_present(self):
        for k in ("UIMainStoryboardFile", "UIMainStoryboardFile~ipad",
                  "UIMainStoryboardFile~iphone", "NSMainNibFile", "NSMainNibFile~ipad"):
            info = dict(SCENE, **{k: "Main"})
            e = self.errs(self.app(self.scene_fs(info)))
            self.assertEqual(len(e), 1, (k, e))
            self.assertIn(k, e[0])

    def test_cli(self):
        d = self.app(self.scene_fs())
        self.assertEqual(c.main([d, "--expect-scene-delegate", "RunnerSceneDelegate",
                                 "--no-main-storyboard"]), 0)
        self.assertEqual(c.main([d, "--expect-scene-delegate", "SceneDelegate"]), 1)



if __name__ == "__main__":
    unittest.main()
