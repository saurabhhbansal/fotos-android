package app.alextran.immich.playback

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger

class PlaybackApiImpl(context: Context, messenger: BinaryMessenger) : PlaybackApi {
  private val ctx = context.applicationContext
  private val audio = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
  private val events = PlaybackEvents(messenger)
  private var receiver: BroadcastReceiver? = null
  private var focus: AudioFocusRequest? = null

  override fun followVolume(isOn: Boolean) {
    receiver?.let { ctx.unregisterReceiver(it) }
    receiver = null
    if (!isOn) {
      return
    }
    val changes = object : BroadcastReceiver() {
      override fun onReceive(context: Context, intent: Intent) {
        if (intent.getIntExtra(STREAM, -1) == AudioManager.STREAM_MUSIC) {
          tellVolume()
        }
      }
    }
    ContextCompat.registerReceiver(ctx, changes, IntentFilter(CHANGED), ContextCompat.RECEIVER_NOT_EXPORTED)
    receiver = changes
    tellVolume()
  }

  private fun tellVolume() = events.volume(audio.getStreamVolume(AudioManager.STREAM_MUSIC).toLong()) {}

  override fun setAudible(isAudible: Boolean) {
    focus?.let { audio.abandonAudioFocusRequest(it) }
    focus = null
    if (!isAudible) {
      return
    }
    val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
      .setAudioAttributes(
        AudioAttributes.Builder()
          .setUsage(AudioAttributes.USAGE_MEDIA)
          .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
          .build()
      )
      .setOnAudioFocusChangeListener({ change ->
        if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
          events.interrupted {}
        }
      }, Handler(Looper.getMainLooper()))
      .build()
    if (audio.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
      focus = request
    }
  }

  private companion object {
    // (sent by Android since its first version, but without a name in its API)
    const val CHANGED = "android.media.VOLUME_CHANGED_ACTION"
    const val STREAM = "android.media.EXTRA_VOLUME_STREAM_TYPE"
  }
}
