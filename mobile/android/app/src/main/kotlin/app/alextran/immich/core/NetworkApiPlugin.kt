package app.alextran.immich.core

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin

class NetworkApiPlugin : FlutterPlugin {
  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    NetworkApi.setUp(binding.binaryMessenger, NetworkApiImpl(binding.applicationContext))
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    NetworkApi.setUp(binding.binaryMessenger, null)
  }
}

private class NetworkApiImpl(private val context: Context) : NetworkApi {
  override fun getAppGroupId(): String = context.packageName

  override fun getClientPointer(): Long {
    return HttpClientManager.getClientPointer()
  }

  override fun setSession(serverUrl: String, token: String) {
    HttpClientManager.setSession(serverUrl, token)
  }

  override fun clearCookies() {
    HttpClientManager.clearCookies()
    HttpClientManager.clearAnswers()
  }
}
