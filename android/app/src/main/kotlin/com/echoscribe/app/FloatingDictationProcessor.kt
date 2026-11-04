package com.echoscribe.app

import java.io.File

data class FloatingDictationResult(
    val text: String,
    val rawFallback: Boolean,
)

/** Runs the two independently selected Floating Dictation stages. */
class FloatingDictationProcessor(
    private val config: NativeDictationConfig,
    private val clientFor: (NativeDictationConfig) -> NativeDictationApiClient,
) {
    fun process(file: File): FloatingDictationResult {
        val raw = clientFor(config.floatingTranscriptionConfig()).transcribe(file)
        if (!config.shouldPostprocessFloating()) return FloatingDictationResult(raw, false)
        return try {
            val llm = config.floatingFormattingConfig()
            if (llm.provider.equals("elevenLabs", ignoreCase = true) ||
                (llm.provider != "localAi" && llm.apiKey.isBlank())
            ) {
                throw IllegalStateException("Floating Dictation text provider is not configured")
            }
            FloatingDictationResult(clientFor(llm).format(raw), false)
        } catch (_: Exception) {
            FloatingDictationResult(raw, true)
        }
    }
}
