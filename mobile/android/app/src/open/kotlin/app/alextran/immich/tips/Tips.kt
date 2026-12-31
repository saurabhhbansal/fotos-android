package app.alextran.immich.tips

import android.app.Activity
import io.flutter.embedding.engine.FlutterEngine

/** Only the build for Google Play has tips (src/play), so this one is built without Google's billing library. */
@Suppress("UNUSED_PARAMETER")
fun registerTips(activity: Activity, engine: FlutterEngine) = Unit
