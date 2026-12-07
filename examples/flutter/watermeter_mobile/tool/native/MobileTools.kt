package com.watermeterai.watermeter_mobile

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var saveResult: MethodChannel.Result? = null
    private var saveBytes: ByteArray? = null
    private var notificationResult: MethodChannel.Result? = null
    private val worker = Executors.newSingleThreadExecutor()
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.watermeterai.mobile/tools").setMethodCallHandler { call, result ->
            when (call.method) {
                "convertHeic" -> {
                    val bytes = call.arguments as? ByteArray
                    if (bytes == null || bytes.size > 20 * 1024 * 1024) result.error("image_size", "Image size not supported", null)
                    else worker.execute {
                        try {
                            var decodeError: Exception? = null
                            var bitmap: Bitmap? = null
                            if (Build.VERSION.SDK_INT >= 28) {
                                try {
                                    bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { decoder, info, _ ->
                                        require(info.size.width.toLong() * info.size.height <= 50_000_000)
                                        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                                    }
                                } catch (error: Exception) { decodeError = error }
                            }
                            if (bitmap == null) {
                                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                                require(bounds.outWidth.toLong() * bounds.outHeight <= 50_000_000)
                                bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                            }
                            if (bitmap == null) throw (decodeError ?: IllegalArgumentException("Unsupported HEIF"))
                            val stream = ByteArrayOutputStream()
                            require(bitmap.compress(Bitmap.CompressFormat.JPEG, 98, stream))
                            bitmap.recycle()
                            val jpeg = stream.toByteArray()
                            Handler(Looper.getMainLooper()).post { result.success(jpeg) }
                        } catch (error: Exception) { Handler(Looper.getMainLooper()).post {
                            result.error("heic_conversion", "System HEIF decoding unavailable", mapOf("type" to error.javaClass.simpleName))
                        } }
                    }
                }
                "exportCsv" -> {
                    if (saveResult != null) result.error("busy", "A save dialog is open", null)
                    else {
                        saveResult = result
                        saveBytes = (call.argument<String>("text") ?: "").toByteArray(Charsets.UTF_8)
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE); type = "text/csv"
                            putExtra(Intent.EXTRA_TITLE, "watermeter-readings.csv")
                        }
                        try { startActivityForResult(intent, 4201) }
                        catch (_: Exception) { saveResult = null; saveBytes = null; result.error("export", "No document picker", null) }
                    }
                }
                "requestNotifications" -> {
                    if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        if (notificationResult != null) result.success(false)
                        else { notificationResult = result; requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 4202) }
                    } else result.success(true)
                }
                "notify" -> {
                    if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) result.success(false)
                    else {
                        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel("readings", "Water meter results", NotificationManager.IMPORTANCE_DEFAULT))
                        val launch = packageManager.getLaunchIntentForPackage(packageName)
                        val pending = PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, "readings") else Notification.Builder(this)
                        manager.notify(4203, builder.setSmallIcon(android.R.drawable.ic_dialog_info)
                            .setContentTitle(call.argument<String>("title") ?: "WaterMeter")
                            .setContentText(call.argument<String>("body") ?: "Recognition completed")
                            .setContentIntent(pending).setAutoCancel(true).build())
                        result.success(true)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 4201) return
        val result = saveResult; val bytes = saveBytes; saveResult = null; saveBytes = null
        if (resultCode != RESULT_OK || data?.data == null || bytes == null) { result?.success(false); return }
        try {
            contentResolver.openOutputStream(data.data!!)?.use { it.write(bytes) } ?: throw IllegalStateException("No output")
            result?.success(true)
        } catch (_: Exception) { result?.error("export", "Could not save CSV", null) }
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 4202) { notificationResult?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED); notificationResult = null }
    }
}
