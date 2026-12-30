package app.alextran.immich.permission

import android.app.Activity
import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.view.WindowManager
import app.alextran.immich.core.ImmichPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding

class PermissionApiImpl(context: Context) : ImmichPlugin(), PermissionApi, ActivityAware {
  private val ctx: Context = context.applicationContext
  private val manageMediaPermissionDelegate = ManageMediaPermissionDelegate(context)

  private var activity: Activity? = null
  private var isPrivate = false

  private val powerManager =
    ctx.getSystemService(Context.POWER_SERVICE) as PowerManager


  override fun isIgnoringBatteryOptimizations(): PermissionStatus {
    if (powerManager.isIgnoringBatteryOptimizations(ctx.packageName)) {
      return PermissionStatus.GRANTED
    }
    return PermissionStatus.DENIED
  }

  override fun hasManageMediaPermission(): Boolean =
    manageMediaPermissionDelegate.hasManageMediaPermission()

  override fun requestManageMediaPermission(callback: (Result<Boolean>) -> Unit) {
    manageMediaPermissionDelegate.requestManageMediaPermission { completeWhenActive(callback, it) }
  }

  override fun manageMediaPermission(callback: (Result<Boolean>) -> Unit) {
    manageMediaPermissionDelegate.manageMediaPermission { completeWhenActive(callback, it) }
  }

  override fun setPrivate(isPrivate: Boolean) {
    this.isPrivate = isPrivate
    applyPrivate()
  }

  private fun applyPrivate() {
    val activity = activity ?: return
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
      activity.setRecentsScreenshotEnabled(!isPrivate)
    } else if (isPrivate) {
      activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    } else {
      activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }
  }

  /** The window of a new activity knows nothing of it. */
  private fun attach(binding: ActivityPluginBinding) {
    activity = binding.activity
    if (isPrivate) applyPrivate()
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    attach(binding)
    manageMediaPermissionDelegate.onAttachedToActivity(binding)
  }

  override fun onDetachedFromActivityForConfigChanges() {
    activity = null
    manageMediaPermissionDelegate.onDetachedFromActivity()
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    attach(binding)
    manageMediaPermissionDelegate.onAttachedToActivity(binding)
  }

  override fun onDetachedFromActivity() {
    activity = null
    manageMediaPermissionDelegate.onDetachedFromActivity()
  }
}
