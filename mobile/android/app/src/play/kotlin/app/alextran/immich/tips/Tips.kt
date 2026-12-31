package app.alextran.immich.tips

import android.app.Activity
import android.os.Handler
import android.os.Looper
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClient.BillingResponseCode
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.ConsumeParams
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

fun registerTips(activity: Activity, engine: FlutterEngine) {
  engine.plugins.add(TipsPlugin(activity))
}

/**
 * Tips to the developer through Google Play's billing. They unlock nothing, so nothing is written down about them: a purchase is
 * thanked for, used up (so that it can be bought again) and forgotten. One that is not used up within three days is paid back.
 *
 * The other side is mobile/lib/drime/tips.dart. All of it runs on the main thread; Google answers on others.
 */
private class TipsPlugin(private val activity: Activity) : FlutterPlugin, MethodChannel.MethodCallHandler {
  private val main = Handler(Looper.getMainLooper())
  private var channel: MethodChannel? = null
  private var client: BillingClient? = null
  private var products = mapOf<String, ProductDetails>()

  /** Purchases that are being used up now. Google may tell about the same one twice. */
  private val finishing = mutableSetOf<String>()

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    channel = MethodChannel(binding.binaryMessenger, "fotos/tips").also { it.setMethodCallHandler(this) }
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    channel?.setMethodCallHandler(null)
    channel = null
    client?.endConnection()
    client = null
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      // also takes up what was paid or allowed while the app was closed
      "load" -> connected(result) { load(it, call.arguments<List<String>>().orEmpty(), result) }
      "buy" -> connected(result) { buy(it, call.arguments<String>().orEmpty(), result) }
      else -> result.notImplemented()
    }
  }

  private fun connected(result: MethodChannel.Result, then: (BillingClient) -> Unit) {
    client?.takeIf { it.isReady }?.let { return then(it) }
    client?.endConnection()
    val made = BillingClient.newBuilder(activity.applicationContext)
      .setListener { answer, purchases -> main.post { onPurchases(answer, purchases.orEmpty()) } }
      .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
      .enableAutoServiceReconnection()
      .build()
    client = made
    var answered = false
    made.startConnection(object : BillingClientStateListener {
      override fun onBillingSetupFinished(answer: BillingResult) {
        main.post {
          if (answered) return@post
          answered = true
          if (answer.responseCode == BillingResponseCode.OK) then(made) else result.fail(answer)
        }
      }

      override fun onBillingServiceDisconnected() = Unit
    })
  }

  private fun load(client: BillingClient, ids: List<String>, result: MethodChannel.Result) {
    open(client) { found -> found.forEach { finish(it) } }
    val wanted = ids.map {
      QueryProductDetailsParams.Product.newBuilder().setProductId(it).setProductType(BillingClient.ProductType.INAPP).build()
    }
    client.queryProductDetailsAsync(QueryProductDetailsParams.newBuilder().setProductList(wanted).build()) { answer, found ->
      main.post {
        if (answer.responseCode != BillingResponseCode.OK) return@post result.fail(answer)
        products = found.productDetailsList.associateBy { it.productId }
        result.success(
          products.values.mapNotNull { product ->
            val price = product.offer ?: return@mapNotNull null
            mapOf(
              "id" to product.productId,
              "name" to product.name,
              "price" to price.formattedPrice,
              "micros" to price.priceAmountMicros,
            )
          }
        )
      }
    }
  }

  /** Purchases that are not used up */
  private fun open(client: BillingClient, then: (List<Purchase>) -> Unit) {
    val query = QueryPurchasesParams.newBuilder().setProductType(BillingClient.ProductType.INAPP).build()
    client.queryPurchasesAsync(query) { answer, found ->
      main.post { if (answer.responseCode == BillingResponseCode.OK) then(found) }
    }
  }

  private val ProductDetails.offer
    get() = oneTimePurchaseOfferDetailsList?.firstOrNull() ?: oneTimePurchaseOfferDetails

  /** Answers when Google's sheet is shown (or can't be). How it went comes as "tip". */
  private fun buy(client: BillingClient, id: String, result: MethodChannel.Result) {
    val product = products[id] ?: return result.error("gone", null, null)
    val item = BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(product)
    product.offer?.offerToken?.let { item.setOfferToken(it) }
    val answer = client.launchBillingFlow(
      activity,
      BillingFlowParams.newBuilder().setProductDetailsParamsList(listOf(item.build())).build(),
    )
    if (answer.responseCode == BillingResponseCode.OK) result.success(null) else result.fail(answer)
  }

  private fun onPurchases(answer: BillingResult, purchases: List<Purchase>) {
    when (answer.responseCode) {
      BillingResponseCode.OK -> {
        if (purchases.any { it.purchaseState == Purchase.PurchaseState.PENDING }) tell("waiting")
        purchases.forEach { finish(it) }
      }
      BillingResponseCode.USER_CANCELED -> tell("cancelled")
      // an earlier tip of the same size still waits to be paid or used up
      BillingResponseCode.ITEM_ALREADY_OWNED -> client?.let { open(it) { found -> onPurchases(OK, found) } }
      else -> tell("failed")
    }
  }

  private fun finish(purchase: Purchase) {
    if (purchase.purchaseState != Purchase.PurchaseState.PURCHASED || !finishing.add(purchase.purchaseToken)) return
    val params = ConsumeParams.newBuilder().setPurchaseToken(purchase.purchaseToken).build()
    // if it fails, the next start does it again
    client?.consumeAsync(params) { _, token -> main.post { finishing.remove(token) } }
    tell("thanks")
  }

  private fun tell(what: String) {
    channel?.invokeMethod("tip", what)
  }

  private companion object {
    val OK: BillingResult = BillingResult.newBuilder().setResponseCode(BillingResponseCode.OK).build()
  }

  private fun MethodChannel.Result.fail(answer: BillingResult) = error("${answer.responseCode}", null, null)
}
