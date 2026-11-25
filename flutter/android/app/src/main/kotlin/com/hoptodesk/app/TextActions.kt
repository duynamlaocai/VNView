package com.hoptodesk.app

import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.systemchannels.ProcessTextChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.text.ProcessTextPlugin
import kotlin.concurrent.thread

class TextActions private constructor(
    private val plugin: ProcessTextPlugin
) : ProcessTextChannel.ProcessTextMethodHandler {
    @Volatile
    private var actions: Map<String, String> = emptyMap()

    override fun queryTextActions(): Map<String, String> = actions

    override fun processTextAction(
        id: String,
        text: String,
        readOnly: Boolean,
        result: MethodChannel.Result
    ) {
        plugin.processTextAction(id, text, readOnly, result)
    }

    companion object {
        fun loadInBackground(engine: FlutterEngine) {
            val plugin = engine.plugins.get(ProcessTextPlugin::class.java) as? ProcessTextPlugin ?: return
            val handler = TextActions(plugin)
            engine.processTextChannel.setMethodHandler(handler)
            thread(name = "TextActions") {
                try {
                    handler.actions = plugin.queryTextActions()
                } catch (e: Exception) {
                    Log.w("TextActions", "text actions not loaded: $e")
                }
            }
        }
    }
}
