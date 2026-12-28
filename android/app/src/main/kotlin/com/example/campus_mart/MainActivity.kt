package com.company.campusmart

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.CalendarContract
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.ImageView
import android.widget.TextView
import com.android.installreferrer.api.InstallReferrerClient
import com.android.installreferrer.api.InstallReferrerStateListener
import com.google.android.gms.ads.nativead.MediaView
import com.google.android.gms.ads.nativead.NativeAd
import com.google.android.gms.ads.nativead.NativeAdView
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.googlemobileads.GoogleMobileAdsPlugin
import io.flutter.plugins.googlemobileads.NativeAdFactory
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private val reminderChannelName = "com.company.campusmart/reminder"
    private val referrerChannelName = "com.company.campusmart/referrer"
    private val pdfCompressChannelName = "com.company.campusmart/pdf_compress"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Register custom AdMob NativeAd factories
        GoogleMobileAdsPlugin.registerNativeAdFactory(
            flutterEngine,
            "boardNativeAd",
            BoardNativeAdFactory(layoutInflater),
        )
        GoogleMobileAdsPlugin.registerNativeAdFactory(
            flutterEngine,
            "confessionReelNativeAd",
            ConfessionReelNativeAdFactory(layoutInflater),
        )

        // Calendar reminder channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, reminderChannelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "openCalendarReminder") {
                    try {
                        val title = call.argument<String>("title") ?: "Campus Reminder"
                        val description = call.argument<String>("description") ?: ""
                        val location = call.argument<String>("location") ?: ""
                        val beginTime = call.argument<Number>("beginTime")?.toLong()
                            ?: System.currentTimeMillis()
                        val endTime = call.argument<Number>("endTime")?.toLong()
                            ?: (beginTime + 3600_000L)
                        val allDay = call.argument<Boolean>("allDay") ?: false

                        val intent = Intent(Intent.ACTION_INSERT).apply {
                            data = CalendarContract.Events.CONTENT_URI
                            putExtra(CalendarContract.Events.TITLE, title)
                            if (description.isNotEmpty()) {
                                putExtra(CalendarContract.Events.DESCRIPTION, description)
                            }
                            if (location.isNotEmpty()) {
                                putExtra(CalendarContract.Events.EVENT_LOCATION, location)
                            }
                            putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, beginTime)
                            putExtra(CalendarContract.EXTRA_EVENT_END_TIME, endTime)
                            putExtra(CalendarContract.EXTRA_EVENT_ALL_DAY, allDay)
                        }

                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("CALENDAR_ERROR", e.message, null)
                    }
                } else {
                    result.notImplemented()
                }
            }

        // Play Store install referrer channel (for campus invite links on fresh install)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, referrerChannelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "getInstallReferrer") {
                    fetchPlayInstallReferrer(result)
                } else {
                    result.notImplemented()
                }
            }

        // Native PDF compressor & page renderer (adaptive resolution + JPEG DCTDecode streams)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, pdfCompressChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "compressPdf" -> {
                        val inputPath = call.argument<String>("path")
                        if (inputPath.isNullOrBlank()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        Thread {
                            val compressedPath = compressPdfFile(inputPath)
                            runOnUiThread {
                                result.success(compressedPath)
                            }
                        }.start()
                    }
                    "renderPdfPages" -> {
                        val inputPath = call.argument<String>("path")
                        val maxPages = call.argument<Number>("maxPages")?.toInt() ?: 1
                        val maxLongEdge =
                            call.argument<Number>("maxLongEdge")?.toFloat() ?: 420f
                        val quality = call.argument<Number>("quality")?.toInt() ?: 78
                        if (inputPath.isNullOrBlank()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        Thread {
                            val rendered = renderPdfPagesToJpeg(
                                inputPath = inputPath,
                                maxPages = maxPages,
                                maxLongEdge = maxLongEdge,
                                jpegQuality = quality,
                            )
                            runOnUiThread {
                                result.success(rendered)
                            }
                        }.start()
                    }
                    "recognizeTextOcr" -> {
                        val paths = call.argument<List<String>>("paths")
                        if (paths.isNullOrEmpty()) {
                            result.success("")
                            return@setMethodCallHandler
                        }
                        Thread {
                            val text = recognizeTextFromImagePaths(paths)
                            runOnUiThread {
                                result.success(text)
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        GoogleMobileAdsPlugin.unregisterNativeAdFactory(flutterEngine, "boardNativeAd")
        GoogleMobileAdsPlugin.unregisterNativeAdFactory(flutterEngine, "confessionReelNativeAd")
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun fetchPlayInstallReferrer(result: MethodChannel.Result) {
        var settled = false
        try {
            val referrerClient = InstallReferrerClient.newBuilder(this).build()
            referrerClient.startConnection(object : InstallReferrerStateListener {
                override fun onInstallReferrerSetupFinished(responseCode: Int) {
                    if (settled) return
                    settled = true
                    try {
                        if (responseCode == InstallReferrerClient.InstallReferrerResponse.OK) {
                            val response = referrerClient.installReferrer
                            result.success(response.installReferrer)
                        } else {
                            result.success(null)
                        }
                    } catch (_: Exception) {
                        result.success(null)
                    } finally {
                        try {
                            referrerClient.endConnection()
                        } catch (_: Exception) {}
                    }
                }

                override fun onInstallReferrerServiceDisconnected() {
                    if (!settled) {
                        settled = true
                        result.success(null)
                    }
                }
            })
        } catch (_: Exception) {
            if (!settled) {
                settled = true
                result.success(null)
            }
        }
    }

    /**
     * Compresses a PDF into a compact %PDF-1.4 file with DCTDecode (JPEG) page streams
     * using adaptive resolution + quality based on page count. Only returns the compressed
     * file if it is strictly smaller than the original and passes PdfRenderer verification.
     */
    private fun compressPdfFile(inputPath: String): String? {
        val inFile = File(inputPath)
        if (!inFile.exists() || inFile.length() == 0L) return null

        val outFile = File(cacheDir, "cmp_pdf_${System.currentTimeMillis()}.pdf")
        var pfd: ParcelFileDescriptor? = null
        var renderer: PdfRenderer? = null

        try {
            pfd = ParcelFileDescriptor.open(inFile, ParcelFileDescriptor.MODE_READ_ONLY)
            renderer = PdfRenderer(pfd)
            val pageCount = renderer.pageCount
            if (pageCount <= 0) return null

            val (maxLongEdge, jpegQuality) = when {
                pageCount <= 8 -> 1560f to 68
                pageCount <= 20 -> 1360f to 64
                else -> 1160f to 60
            }

            val totalObjs = 2 + pageCount * 3
            val objOffsets = LongArray(totalObjs + 1)
            var offset = 0L

            FileOutputStream(outFile).buffered(64 * 1024).use { bos ->
                fun writeBytes(bytes: ByteArray) {
                    bos.write(bytes)
                    offset += bytes.size
                }

                fun writeAscii(text: String) {
                    writeBytes(text.toByteArray(Charsets.US_ASCII))
                }

                // Header + binary marker bytes
                writeAscii("%PDF-1.4\n")
                writeBytes(
                    byteArrayOf(
                        '%'.code.toByte(),
                        0xE2.toByte(),
                        0xE3.toByte(),
                        0xCF.toByte(),
                        0xD3.toByte(),
                        '\n'.code.toByte(),
                    )
                )

                // 1: Catalog
                objOffsets[1] = offset
                writeAscii("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")

                // 2: Pages tree
                val kids = (0 until pageCount).joinToString(" ") { p -> "${3 + p * 3} 0 R" }
                objOffsets[2] = offset
                writeAscii("2 0 obj\n<< /Type /Pages /Kids [ $kids ] /Count $pageCount >>\nendobj\n")

                for (p in 0 until pageCount) {
                    val page = renderer.openPage(p)
                    val origW = max(1, page.width)
                    val origH = max(1, page.height)
                    val longEdge = max(origW, origH).toFloat()
                    val scale = min(2.2f, maxLongEdge / longEdge)
                    val renderW = max(200, (origW * scale).roundToInt())
                    val renderH = max(200, (origH * scale).roundToInt())

                    val bitmap = Bitmap.createBitmap(renderW, renderH, Bitmap.Config.ARGB_8888)
                    val jpegBytes: ByteArray
                    try {
                        Canvas(bitmap).drawColor(Color.WHITE)
                        page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        val jpegOut = ByteArrayOutputStream()
                        bitmap.compress(Bitmap.CompressFormat.JPEG, jpegQuality, jpegOut)
                        jpegBytes = jpegOut.toByteArray()
                    } finally {
                        bitmap.recycle()
                        page.close()
                    }

                    val pageId = 3 + p * 3
                    val contentId = pageId + 1
                    val imgId = pageId + 2

                    objOffsets[pageId] = offset
                    writeAscii(
                        "$pageId 0 obj\n" +
                            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $origW $origH] " +
                            "/Resources << /XObject << /Im0 $imgId 0 R >> >> " +
                            "/Contents $contentId 0 R >>\nendobj\n"
                    )

                    val contentBytes =
                        "q\n$origW 0 0 $origH 0 0 cm\n/Im0 Do\nQ\n".toByteArray(Charsets.US_ASCII)
                    objOffsets[contentId] = offset
                    writeAscii("$contentId 0 obj\n<< /Length ${contentBytes.size} >>\nstream\n")
                    writeBytes(contentBytes)
                    writeAscii("\nendstream\nendobj\n")

                    objOffsets[imgId] = offset
                    writeAscii(
                        "$imgId 0 obj\n" +
                            "<< /Type /XObject /Subtype /Image /Width $renderW /Height $renderH " +
                            "/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode " +
                            "/Length ${jpegBytes.size} >>\nstream\n"
                    )
                    writeBytes(jpegBytes)
                    writeAscii("\nendstream\nendobj\n")
                }

                val xrefOffset = offset
                writeAscii("xref\n0 ${totalObjs + 1}\n")
                writeAscii("0000000000 65535 f \n")
                for (id in 1..totalObjs) {
                    writeAscii(String.format(Locale.US, "%010d 00000 n \n", objOffsets[id]))
                }
                writeAscii(
                    "trailer\n<< /Size ${totalObjs + 1} /Root 1 0 R >>\n" +
                        "startxref\n$xrefOffset\n%%EOF\n"
                )
                bos.flush()
            }

            if (!outFile.exists() || outFile.length() == 0L || outFile.length() >= inFile.length()) {
                outFile.delete()
                return null
            }

            // Sanity-check the generated PDF with PdfRenderer before returning it.
            val verifyPfd = ParcelFileDescriptor.open(outFile, ParcelFileDescriptor.MODE_READ_ONLY)
            val verifyRenderer = PdfRenderer(verifyPfd)
            val verifiedCount = verifyRenderer.pageCount
            verifyRenderer.close()
            verifyPfd.close()

            if (verifiedCount != pageCount) {
                outFile.delete()
                return null
            }

            return outFile.absolutePath
        } catch (_: Exception) {
            outFile.delete()
            return null
        } finally {
            try {
                renderer?.close()
            } catch (_: Exception) {}
            try {
                pfd?.close()
            } catch (_: Exception) {}
        }
    }

    /**
     * Renders up to [maxPages] pages of a PDF into JPEG images in cacheDir.
     * Used for Page-1 PDF thumbnails and first-2-page AI vision extraction.
     */
    private fun renderPdfPagesToJpeg(
        inputPath: String,
        maxPages: Int,
        maxLongEdge: Float,
        jpegQuality: Int,
    ): Map<String, Any>? {
        val inFile = File(inputPath)
        if (!inFile.exists() || inFile.length() == 0L || maxPages <= 0) return null

        var pfd: ParcelFileDescriptor? = null
        var renderer: PdfRenderer? = null
        val paths = ArrayList<String>()

        try {
            pfd = ParcelFileDescriptor.open(inFile, ParcelFileDescriptor.MODE_READ_ONLY)
            renderer = PdfRenderer(pfd)
            val totalPages = renderer.pageCount
            val count = min(totalPages, maxPages)
            if (count <= 0) return null

            val stamp = System.currentTimeMillis()
            for (p in 0 until count) {
                val page = renderer.openPage(p)
                val origW = max(1, page.width)
                val origH = max(1, page.height)
                val longEdge = max(origW, origH).toFloat()
                val scale = min(2.5f, maxLongEdge / longEdge)
                val renderW = max(160, (origW * scale).roundToInt())
                val renderH = max(160, (origH * scale).roundToInt())

                val bitmap = Bitmap.createBitmap(renderW, renderH, Bitmap.Config.ARGB_8888)
                val outFile = File(cacheDir, "pdf_rend_${stamp}_p${p}.jpg")
                try {
                    Canvas(bitmap).drawColor(Color.WHITE)
                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    FileOutputStream(outFile).use { fos ->
                        bitmap.compress(
                            Bitmap.CompressFormat.JPEG,
                            jpegQuality.coerceIn(35, 95),
                            fos,
                        )
                        fos.flush()
                    }
                    if (outFile.exists() && outFile.length() > 0L) {
                        paths.add(outFile.absolutePath)
                    }
                } finally {
                    bitmap.recycle()
                    page.close()
                }
            }

            if (paths.isEmpty()) return null
            return mapOf(
                "pageCount" to totalPages,
                "paths" to paths,
            )
        } catch (_: Exception) {
            return null
        } finally {
            try {
                renderer?.close()
            } catch (_: Exception) {}
            try {
                pfd?.close()
            } catch (_: Exception) {}
        }
    }

    /**
     * Runs on-device ML Kit Latin OCR sequentially across image files
     * (notice images and/or rendered PDF page JPEGs). Returns trimmed text or "".
     */
    private fun recognizeTextFromImagePaths(paths: List<String>): String {
        val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        val sections = ArrayList<String>()
        try {
            for (path in paths) {
                val file = File(path)
                if (!file.exists() || file.length() == 0L) continue
                try {
                    val inputImage = InputImage.fromFilePath(this, Uri.fromFile(file))
                    val resultText = Tasks.await(recognizer.process(inputImage)).text.trim()
                    if (resultText.isNotEmpty()) {
                        sections.add(resultText)
                    }
                } catch (_: Exception) {}
            }
        } finally {
            try {
                recognizer.close()
            } catch (_: Exception) {}
        }
        return sections.joinToString("\n\n").trim()
    }
}

private fun applyRoundedOutline(view: View, radiusDp: Float) {
    val radiusPx = android.util.TypedValue.applyDimension(
        android.util.TypedValue.COMPLEX_UNIT_DIP,
        radiusDp,
        view.resources.displayMetrics,
    )
    view.outlineProvider = object : android.view.ViewOutlineProvider() {
        override fun getOutline(target: View, outline: android.graphics.Outline) {
            outline.setRoundRect(0, 0, target.width, target.height, radiusPx)
        }
    }
    view.clipToOutline = true
}

private class BoardNativeAdFactory(
    private val layoutInflater: LayoutInflater,
) : NativeAdFactory {
    override fun createNativeAd(
        nativeAd: NativeAd,
        customOptions: MutableMap<String, Any>?,
    ): NativeAdView {
        val adView = layoutInflater.inflate(R.layout.native_board_ad, null) as NativeAdView
        adView.layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        applyRoundedOutline(adView, 14f)

        val mediaView = adView.findViewById<MediaView>(R.id.ad_media)
        mediaView.setImageScaleType(ImageView.ScaleType.FIT_CENTER)
        adView.mediaView = mediaView

        val headlineView = adView.findViewById<TextView>(R.id.ad_headline)
        headlineView.text = nativeAd.headline ?: ""
        adView.headlineView = headlineView

        val bodyView = adView.findViewById<TextView>(R.id.ad_body)
        val body = nativeAd.body ?: nativeAd.advertiser
        if (body.isNullOrBlank()) {
            bodyView.visibility = View.GONE
        } else {
            bodyView.visibility = View.VISIBLE
            bodyView.text = body
        }
        adView.bodyView = bodyView

        val iconView = adView.findViewById<ImageView>(R.id.ad_app_icon)
        val icon = nativeAd.icon
        if (icon == null) {
            iconView.visibility = View.GONE
        } else {
            iconView.visibility = View.VISIBLE
            iconView.setImageDrawable(icon.drawable)
        }
        adView.iconView = iconView

        val ctaView = adView.findViewById<Button>(R.id.ad_call_to_action)
        val cta = nativeAd.callToAction
        if (cta.isNullOrBlank()) {
            ctaView.visibility = View.INVISIBLE
        } else {
            ctaView.visibility = View.VISIBLE
            ctaView.text = cta
        }
        adView.callToActionView = ctaView

        adView.setNativeAd(nativeAd)
        return adView
    }
}

private class ConfessionReelNativeAdFactory(
    private val layoutInflater: LayoutInflater,
) : NativeAdFactory {
    override fun createNativeAd(
        nativeAd: NativeAd,
        customOptions: MutableMap<String, Any>?,
    ): NativeAdView {
        val adView =
            layoutInflater.inflate(R.layout.native_confession_reel_ad, null) as NativeAdView
        adView.layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        applyRoundedOutline(adView, 28f)

        val mediaView = adView.findViewById<MediaView>(R.id.ad_media)
        mediaView.setImageScaleType(ImageView.ScaleType.CENTER_CROP)
        adView.mediaView = mediaView

        val advertiserView = adView.findViewById<TextView>(R.id.ad_advertiser)
        val adv = nativeAd.advertiser ?: nativeAd.store
        if (adv.isNullOrBlank()) {
            advertiserView.visibility = View.GONE
        } else {
            advertiserView.visibility = View.VISIBLE
            advertiserView.text = adv
        }
        adView.advertiserView = advertiserView

        val headlineView = adView.findViewById<TextView>(R.id.ad_headline)
        headlineView.text = nativeAd.headline ?: ""
        adView.headlineView = headlineView

        val bodyView = adView.findViewById<TextView>(R.id.ad_body)
        val body = nativeAd.body
        if (body.isNullOrBlank()) {
            bodyView.visibility = View.GONE
        } else {
            bodyView.visibility = View.VISIBLE
            bodyView.text = body
        }
        adView.bodyView = bodyView

        val iconView = adView.findViewById<ImageView>(R.id.ad_app_icon)
        val icon = nativeAd.icon
        if (icon == null) {
            iconView.visibility = View.GONE
        } else {
            iconView.visibility = View.VISIBLE
            iconView.setImageDrawable(icon.drawable)
        }
        adView.iconView = iconView

        val ctaView = adView.findViewById<Button>(R.id.ad_call_to_action)
        ctaView.text = nativeAd.callToAction ?: "Learn More"
        adView.callToActionView = ctaView

        adView.setNativeAd(nativeAd)
        return adView
    }
}
