package app.alextran.immich.connectivity

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.ContextCompat

/** Tells the open app when the network, the charger or the photos of the phone changed. */
class PhoneWatch(private val ctx: Context, private val events: PhoneEvents) {
  private val main = Handler(Looper.getMainLooper())
  private var isOn = false

  /** What was told last: Android reports every change of the signal. */
  private var lastNetwork: Any? = null

  private fun tell(change: PhoneChange) {
    if (isOn) {
      events.onChanged(change) {}
    }
  }

  private val network = object : ConnectivityManager.NetworkCallback() {
    override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
      val now = Triple(
        network,
        capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED),
        capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
      )
      if (now != lastNetwork) {
        lastNetwork = now
        tell(PhoneChange.NETWORK)
      }
    }

    override fun onLost(network: Network) {
      lastNetwork = null
      tell(PhoneChange.NETWORK)
    }
  }

  private val power = object : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = tell(PhoneChange.POWER)
  }

  private val photos = object : ContentObserver(main) {
    override fun onChange(selfChange: Boolean) = tell(PhoneChange.PHOTOS)
  }

  fun start() {
    if (isOn) {
      return
    }
    isOn = true
    ctx.getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(network, main)
    val filter = IntentFilter().apply {
      addAction(Intent.ACTION_POWER_CONNECTED)
      addAction(Intent.ACTION_POWER_DISCONNECTED)
      addAction(android.os.PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
    }
    ContextCompat.registerReceiver(ctx, power, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
    for (uri in listOf(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, MediaStore.Video.Media.EXTERNAL_CONTENT_URI)) {
      ctx.contentResolver.registerContentObserver(uri, true, photos)
    }
  }

  fun stop() {
    if (!isOn) {
      return
    }
    isOn = false
    ctx.getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(network)
    ctx.unregisterReceiver(power)
    ctx.contentResolver.unregisterContentObserver(photos)
  }
}
