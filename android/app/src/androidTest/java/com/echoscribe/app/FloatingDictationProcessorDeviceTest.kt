package com.echoscribe.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class FloatingDictationProcessorDeviceTest {
    @Test
    fun selectedStagesRunOnDeviceAndRawModeSkipsTextTransfer() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val audio = java.io.File.createTempFile("floating-device-", ".m4a", context.cacheDir)
        audio.writeBytes(byteArrayOf(1, 2, 3))
        val visited = mutableListOf<String>()
        val uses = mutableListOf<Pair<String, String>>()
        val keyboardKey = CharArray(3) { 'k' }.concatToString()
        val sttKey = CharArray(3) { 's' }.concatToString()
        val textKey = CharArray(3) { 't' }.concatToString()
        val config = NativeDictationConfig(
            enabled = true, floatingEnabled = true, provider = "openai", brandName = "GPT",
            apiKey = keyboardKey, targetLanguageCode = "auto", dictationPrompt = "Preserve place names",
            transcriptionModel = "gpt-transcribe", formattingModel = "gpt-5-mini", reasoningEffort = "none",
            supportsDictation = true, localAiLlmUrl = "", localAiWhisperUrl = "",
            floatingSttProvider = "elevenLabs", floatingSttBrandName = "ElevenLabs",
            floatingSttApiKey = sttKey, floatingSttModel = "scribe_v2",
            floatingSttSupportsDictation = true,
            floatingLlmProvider = "anthropic", floatingLlmBrandName = "Claude",
            floatingLlmApiKey = textKey, floatingLlmModel = "claude-haiku-5-5",
            floatingPostprocessEnabled = true,
        )
        fun processor(settings: NativeDictationConfig, allowText: Boolean = true) =
            FloatingDictationProcessor(settings) { selected ->
                NativeDictationApiClient(
                    selected,
                    consentCheck = { use ->
                        uses.add(selected.provider to use)
                        use != "text" || allowText
                    },
                ) { url ->
                    visited.add(url.toString())
                    val response = if (url.host == "api.elevenlabs.io") {
                        """{"text":"三千円を十五日に千日前で支払う。"}"""
                    } else {
                        """{"stop_reason":"end_turn","content":[{"type":"text","text":"3,000円を15日に千日前で支払う。"}]}"""
                    }
                    FakeConnection(url, response)
                }
            }
        try {
            val formatted = processor(config).process(audio)
            assertEquals("3,000円を15日に千日前で支払う。", formatted.text)
            assertFalse(formatted.rawFallback)
            assertEquals(2, visited.size)
            assertTrue(visited[0].contains("api.elevenlabs.io/v1/speech-to-text"))
            assertTrue(visited[1].contains("api.anthropic.com/v1/messages"))
            assertTrue(uses.contains("elevenLabs" to "fileAudio"))
            assertTrue(uses.contains("anthropic" to "text"))

            visited.clear()
            val raw = processor(config.copy(floatingPostprocessEnabled = false)).process(audio)
            assertEquals("三千円を十五日に千日前で支払う。", raw.text)
            assertFalse(raw.rawFallback)
            assertEquals(1, visited.size)

            visited.clear()
            val denied = processor(config, allowText = false).process(audio)
            assertEquals("三千円を十五日に千日前で支払う。", denied.text)
            assertTrue(denied.rawFallback)
            assertEquals(1, visited.size)
        } finally {
            audio.delete()
        }
    }

    private class FakeConnection(url: URL, private val response: String) : HttpURLConnection(url) {
        val body = ByteArrayOutputStream()
        override fun connect() = Unit
        override fun disconnect() = Unit
        override fun usingProxy() = false
        override fun getOutputStream() = body
        override fun getResponseCode() = 200
        override fun getInputStream(): InputStream = ByteArrayInputStream(response.toByteArray())
    }
}
