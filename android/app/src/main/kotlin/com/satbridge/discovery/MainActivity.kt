package com.satbridge.discovery

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private lateinit var mdnsScanner: RawMdnsScanner

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        mdnsScanner = RawMdnsScanner(applicationContext)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "satbridge/mdns_control",
        ).setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
            when (call.method) {
                "startScan" -> {
                    val serviceTypes =
                        call.argument<List<String>>("serviceTypes").orEmpty()
                    val timeoutMs =
                        call.argument<Number>("timeoutMs")?.toInt() ?: 4000
                    mdnsScanner.startScan(serviceTypes, timeoutMs)
                    result.success(null)
                }

                "stopScan" -> {
                    mdnsScanner.stopScan()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }

        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "satbridge/mdns_events",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                mdnsScanner.setEventSink(events)
            }

            override fun onCancel(arguments: Any?) {
                mdnsScanner.setEventSink(null)
            }
        })
    }

    override fun onDestroy() {
        if (::mdnsScanner.isInitialized) {
            mdnsScanner.stopScan()
        }
        super.onDestroy()
    }
}
