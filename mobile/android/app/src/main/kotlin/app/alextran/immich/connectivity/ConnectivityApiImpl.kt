package app.alextran.immich.connectivity

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.PowerManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger

class ConnectivityApiImpl(context: Context, messenger: BinaryMessenger) : ConnectivityApi, FlutterPlugin {
  private val ctx = context.applicationContext
  private val watch = PhoneWatch(ctx, PhoneEvents(messenger))

  private val connectivityManager =
    context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

  override fun getCapabilities(): List<NetworkCapability> {
    val capabilities = connectivityManager.getNetworkCapabilities(connectivityManager.activeNetwork)
      ?: return emptyList()

    val hasWifi = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
      capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI_AWARE)
    val hasCellular = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
    val hasVpn = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
    val isUnmetered = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)

    return buildList {
      if (hasWifi) add(NetworkCapability.WIFI)
      if (hasCellular) add(NetworkCapability.CELLULAR)
      if (hasVpn) {
        add(NetworkCapability.VPN)
        if (!hasWifi && !hasCellular) {
          // The VPN does not say what it runs over: what else is connected does. Without Wi-Fi, assume mobile data.
          add(if (isOnWifi()) NetworkCapability.WIFI else NetworkCapability.CELLULAR)
        }
      }
      if (isUnmetered) add(NetworkCapability.UNMETERED)
      if (!isUnmetered &&
        connectivityManager.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
      ) {
        add(NetworkCapability.DATA_SAVER)
      }
    }
  }

  override fun getLimits() = PhoneLimits(
    isPowerSaving = ctx.getSystemService(PowerManager::class.java).isPowerSaveMode,
    isBackgroundRestricted = ctx.getSystemService(ActivityManager::class.java).isBackgroundRestricted,
  )

  override fun exits(since: Long): List<AppExit> =
    ctx.getSystemService(ActivityManager::class.java)
      .getHistoricalProcessExitReasons(null, 0, 20)
      .filter { it.timestamp > since && it.processName == ctx.packageName }
      .sortedBy { it.timestamp }
      .map { AppExit(at = it.timestamp, reason = nameOf(it.reason), note = it.description) }

  private fun nameOf(reason: Int) = when (reason) {
    ApplicationExitInfo.REASON_CRASH -> "crashed"
    ApplicationExitInfo.REASON_CRASH_NATIVE -> "crashed in native code"
    ApplicationExitInfo.REASON_ANR -> "did not answer"
    ApplicationExitInfo.REASON_LOW_MEMORY -> "ended for lack of memory"
    ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "ended for using too much"
    ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "did not start"
    ApplicationExitInfo.REASON_SIGNALED -> "ended by a signal"
    ApplicationExitInfo.REASON_USER_REQUESTED, ApplicationExitInfo.REASON_USER_STOPPED -> "ended by the person"
    ApplicationExitInfo.REASON_EXIT_SELF -> "ended itself"
    ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "ended after a permission changed"
    else -> "ended by Android ($reason)"
  }

  override fun watch() = watch.start()

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {}

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) = watch.stop()

  /** Among all connected networks. (Whether Wi-Fi is switched on would need a permission of its own.) */
  @Suppress("DEPRECATION")
  private fun isOnWifi() = connectivityManager.allNetworks.any {
    connectivityManager.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
  }
}
