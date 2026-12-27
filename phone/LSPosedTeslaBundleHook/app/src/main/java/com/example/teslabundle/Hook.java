package com.example.teslabundle;

import android.content.Context;
import android.util.Log;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodReplacement;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.XposedHelpers;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

import java.io.File;

/**
 * LSPosed module: make the Tesla Android app load its React Native JS bundle
 * from an external patched file instead of the APK's assets/index.android.bundle.
 *
 * Target: com.teslamotors.tesla (Android 4.63.5 / 4.63.5-4961)
 *
 * Hook point:
 *   com.facebook.react.bridge.JSBundleLoader.createAssetLoader(Context, String, boolean)
 *   -> if <app files dir>/patched.bundle (or external files dir) exists,
 *      return JSBundleLoader.createFileLoader(patchedPath) instead.
 *
 * This does NOT modify the APK, so the original signature is preserved
 * (no uninstall / no re-login).
 */
public class Hook implements IXposedHookLoadPackage {

    private static final String TAG = "TeslaBundleHook";
    private static final String TARGET_PACKAGE = "com.teslamotors.tesla";
    private static final String JSBUNDLELOADER = "com.facebook.react.bridge.JSBundleLoader";
    private static final String BUNDLE_FILE_NAME = "patched.bundle";

    private static void log(String msg) {
        XposedBridge.log(TAG + ": " + msg);
        try {
            Log.i(TAG, msg);
        } catch (Throwable ignored) {
        }
    }

    private static File findPatchedBundle(Context ctx) {
        try {
            File internal = new File(ctx.getFilesDir(), BUNDLE_FILE_NAME);
            if (internal.isFile() && internal.length() > 0) {
                return internal;
            }
        } catch (Throwable ignored) {
        }
        try {
            File extDir = ctx.getExternalFilesDir(null);
            if (extDir != null) {
                File external = new File(extDir, BUNDLE_FILE_NAME);
                if (external.isFile() && external.length() > 0) {
                    return external;
                }
            }
        } catch (Throwable ignored) {
        }
        return null;
    }

    @Override
    public void handleLoadPackage(final XC_LoadPackage.LoadPackageParam lpparam) throws Throwable {
        if (!TARGET_PACKAGE.equals(lpparam.packageName)) {
            return;
        }
        log("loaded in " + lpparam.packageName + " process=" + lpparam.processName);

        try {
            final Class<?> jsb = XposedHelpers.findClass(JSBUNDLELOADER, lpparam.classLoader);
            log("found " + JSBUNDLELOADER);

            XposedHelpers.findAndHookMethod(
                    jsb,
                    "createAssetLoader",
                    Context.class, String.class, boolean.class,
                    new XC_MethodReplacement() {
                        @Override
                        protected Object replaceHookedMethod(MethodHookParam param) throws Throwable {
                            Context ctx = (Context) param.args[0];
                            String assetName = (String) param.args[1];
                            try {
                                boolean isMain = (assetName == null)
                                        || assetName.contains("index.android.bundle");
                                File patched = isMain ? findPatchedBundle(ctx) : null;
                                if (patched != null) {
                                    log("redirect asset '" + assetName + "' -> "
                                            + patched.getAbsolutePath()
                                            + " (" + patched.length() + " bytes)");
                                    return XposedHelpers.callStaticMethod(
                                            jsb, "createFileLoader", patched.getAbsolutePath());
                                }
                                if (isMain) {
                                    log("patched.bundle not found, falling back to APK asset '"
                                            + assetName + "'");
                                }
                            } catch (Throwable t) {
                                log("replace error, fallback to asset: " + t);
                            }
                            return XposedHelpers.callStaticMethod(
                                    jsb, "createAssetLoader", param.args);
                        }
                    });

            log("hook installed: JSBundleLoader.createAssetLoader");
        } catch (Throwable t) {
            log("HOOK ERROR: " + t);
        }
    }
}
