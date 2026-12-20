package com.cssrs2662.aaalicepocket

import android.content.Intent
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var questionNotifications: AgentQuestionNotifications? = null
    private var assetCopyChannel: AndroidAssetCopyChannel? = null
    private var fileExportChannel: AndroidFileExportChannel? = null
    private var generationServiceChannel: MethodChannel? = null
    private var imageShareChannel: AndroidImageShareChannel? = null
    private var displayRefreshRate: DisplayRefreshRateChannel? = null
    private var appInstaller: AndroidAppInstaller? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Follow the system's adaptive / LTPO refresh rate by default.
        // Dart requests the fastest mode only when the user explicitly turns on
        // the High Refresh Rate setting.
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        appInstaller = AndroidAppInstaller(this, flutterEngine.dartExecutor.binaryMessenger)
        displayRefreshRate = DisplayRefreshRateChannel(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
        imageShareChannel = AndroidImageShareChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        questionNotifications = AgentQuestionNotifications(this, flutterEngine.dartExecutor.binaryMessenger)
        fileExportChannel = AndroidFileExportChannel(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
        assetCopyChannel = AndroidAssetCopyChannel(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
        generationServiceChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            GENERATION_SERVICE_CHANNEL,
        ).apply {
            setMethodCallHandler { call, result ->
                try {
                    val serviceIntent = Intent(
                        this@MainActivity,
                        GenerationForegroundService::class.java,
                    )
                    when (call.method) {
                        "start" -> {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(serviceIntent)
                            } else {
                                startService(serviceIntent)
                            }
                            result.success(null)
                        }
                        "stop" -> {
                            GenerationForegroundService.clearProgress()
                            stopService(serviceIntent)
                            result.success(null)
                        }
                        "updateProgress" -> {
                            val current = call.argument<Int>("current")
                            val progress = if (current == null) null else GenerationForegroundService.Progress(
                                current,
                                requireNotNull(call.argument<Int>("total")),
                                requireNotNull(call.argument<Int>("percent")),
                                call.argument<Boolean>("queue") == true,
                            )
                            GenerationForegroundService.updateProgress(progress)
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    result.error(
                        "generation_service_failed",
                        error.message ?: "Unable to update generation service",
                        null,
                    )
                }
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MEDIA_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "saveImageFromPath" -> {
                    val sourcePath = call.argument<String>("sourcePath")
                    val fileName = call.argument<String>("fileName")
                    val mimeType = call.argument<String>("mimeType") ?: "image/png"
                    if (sourcePath.isNullOrBlank() || fileName.isNullOrBlank()) {
                        result.error(
                            "invalid_arguments",
                            "sourcePath and fileName are required",
                            null,
                        )
                        return@setMethodCallHandler
                    }
                    fileExportChannel?.saveImageToPictures(
                        sourcePath = sourcePath,
                        displayName = fileName,
                        mimeType = mimeType,
                        result = result,
                    ) ?: result.error(
                        "export_unavailable",
                        "Android file exporter is unavailable",
                        null,
                    )
                }
                "imageExists" -> {
                    val uri = call.argument<String>("uri")
                    if (uri.isNullOrBlank()) {
                        result.error("invalid_arguments", "uri is required", null)
                        return@setMethodCallHandler
                    }
                    fileExportChannel?.mediaImageExists(uri, result)
                        ?: result.success(false)
                }
                "findImage" -> {
                    val sha256 = call.argument<String>("sha256")
                    val size = call.argument<Number>("size")?.toLong()
                    if (sha256.isNullOrBlank() || size == null || size <= 0) {
                        result.error("invalid_arguments", "sha256 and size are required", null)
                        return@setMethodCallHandler
                    }
                    fileExportChannel?.findMediaImage(sha256, size, result)
                        ?: result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (appInstaller?.onActivityResult(requestCode) == true) return
        fileExportChannel?.onActivityResult(requestCode, resultCode, data)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        imageShareChannel?.accept(intent)
        questionNotifications?.onNewIntent(intent)
    }

    override fun onDestroy() {
        appInstaller?.dispose()
        appInstaller = null
        imageShareChannel?.dispose()
        imageShareChannel = null
        questionNotifications?.dispose()
        questionNotifications = null
        assetCopyChannel?.dispose()
        assetCopyChannel = null
        fileExportChannel?.dispose()
        fileExportChannel = null
        generationServiceChannel?.setMethodCallHandler(null)
        generationServiceChannel = null
        displayRefreshRate?.dispose()
        displayRefreshRate = null
        super.onDestroy()
    }

    private companion object {
        const val MEDIA_CHANNEL = "com.aaalice.nai_launcher/media_store"
        const val GENERATION_SERVICE_CHANNEL =
            "com.aaalice.nai_launcher/generation_service"
    }
}
