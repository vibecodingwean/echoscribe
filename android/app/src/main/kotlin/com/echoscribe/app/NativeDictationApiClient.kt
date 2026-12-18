package com.echoscribe.app

import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

class NativeDictationApiClient(
    private val config: NativeDictationConfig,
    private val consentCheck: (String) -> Boolean = { false },
    private val connectionFactory: (URL) -> HttpURLConnection = { it.openConnection() as HttpURLConnection },
) {
    private val activeUse = ThreadLocal<String>()

    private fun requireConsent(use: String = activeUse.get() ?: "text") {
        if (!consentCheck(use)) {
            throw IllegalStateException("Open EchoScribe and allow AI sharing with ${config.brandName.ifBlank { "this provider" }} before using dictation.")
        }
    }

    private fun <T> withConsent(use: String, action: () -> T): T {
        requireConsent(use)
        activeUse.set(use)
        return try { action() } finally { activeUse.remove() }
    }
    internal companion object {
        const val DEFAULT_LOCAL_AI_FORMATTING_MODEL = "qwen2.5:7b"

        fun effectiveGeminiFormattingModel(model: String): String = when (model) {
            // Retained native settings can be used before Flutter next syncs them.
            "gemini-3.1-pro-preview", "gemini-4-argon" -> "gemini-4-carbon"
            "" -> "gemini-3.8-flash"
            else -> model
        }

        fun effectiveGeminiTranscriptionModel(model: String): String = when (model) {
            // Native settings can outlive a Flutter settings sync after an upgrade.
            "", "gemini-3.5-transcribe" -> "gemini-transcribe-1"
            else -> model
        }

        fun effectiveOpenAiFormattingModel(model: String): String = when (model) {
            "gpt-6.2-astra" -> "gpt-6.3-astra"
            else -> model
        }

        fun buildGeminiFormattingRequest(model: String, systemPrompt: String, userPrompt: String): JSONObject {
            val body = JSONObject()
                .put(
                    "systemInstruction",
                    JSONObject().put("parts", JSONArray().put(JSONObject().put("text", systemPrompt))),
                )
                .put(
                    "contents",
                    JSONArray().put(
                        JSONObject()
                            .put("role", "user")
                            .put("parts", JSONArray().put(JSONObject().put("text", userPrompt))),
                    ),
                )
            if (model == "gemini-4-carbon") {
                body.put(
                    "generationConfig",
                    JSONObject().put("maxOutputTokens", 32768).put(
                        "thinkingConfig", JSONObject().put("thinkingLevel", "low"),
                    ),
                )
            } else if (model != "gemini-3.1-pro-preview") {
                body.put(
                    "generationConfig",
                    JSONObject().put("thinkingConfig", JSONObject().put("thinkingBudget", 0)),
                )
            }
            return body
        }
    }

    fun preflightLocalAi() {
        if (config.provider != "localAi") return
        withConsent("fileAudio") {
            preflightLocalAiWhisper()
            preflightLocalAiLlm()
        }
    }

    fun preflightLocalAiAudio() {
        if (config.provider != "localAi") return
        withConsent("fileAudio") { preflightLocalAiWhisper() }
    }

    fun transcribe(file: File): String {
        return withConsent("fileAudio") { when (config.provider) {
            "openai" -> transcribeOpenAi(file)
            "gemini" -> transcribeGemini(file)
            "xai" -> transcribeXai(file)
            "localAi" -> transcribeLocalAi(file)
            "elevenLabs", "elevenlabs" -> transcribeElevenLabs(file)
            else -> throw IllegalStateException("Speech input not supported for ${config.brandName.ifBlank { "this provider" }}")
        } }
    }

    fun format(rawText: String): String {
        val raw = rawText.trim()
        if (raw.isBlank()) return raw
        if (isElevenLabs()) return raw
        return rewrite(
            systemPrompt = "You format dictated speech transcripts into final text input. Output only the final text.",
            userPrompt = "${config.dictationPrompt}\n\nRaw text:\n$raw",
        )
    }

    /**
     * Generic chat/rewrite helper for IME AI sheets (grammar, tone, assist, translate).
     * Uses formattingModel and the same provider keys as dictation formatting.
     */
    fun rewrite(systemPrompt: String, userPrompt: String, variantCount: Int = 1): List<String> {
        return withConsent("text") {
        val system = systemPrompt.trim().ifBlank {
            "You rewrite user text. Output only the rewritten text."
        }
        val user = userPrompt.trim()
        if (user.isBlank()) return@withConsent emptyList()
        val count = variantCount.coerceIn(1, 3)
        when (config.provider) {
            "openai" -> List(count) {
                chatCompletions(
                    endpoint = "https://api.openai.com/v1/chat/completions",
                    includeReasoning = true,
                    systemPrompt = system,
                    userPrompt = user,
                )
            }
            "xai" -> List(count) {
                chatCompletions(
                    endpoint = "https://api.x.ai/v1/chat/completions",
                    includeReasoning = true,
                    systemPrompt = system,
                    userPrompt = user,
                )
            }
            "gemini" -> List(count) { chatGemini(system, user) }
            "anthropic" -> List(count) { chatAnthropic(system, user) }
            "localAi" -> List(count) { chatLocalAi(system, user) }
            else -> throw IllegalStateException(
                "AI rewrite not supported for ${config.brandName.ifBlank { "this provider" }}",
            )
        }.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        }
    }

    fun rewrite(systemPrompt: String, userPrompt: String): String {
        return rewrite(systemPrompt, userPrompt, variantCount = 1).firstOrNull().orEmpty()
    }

    private fun isElevenLabs(): Boolean {
        return config.provider.equals("elevenLabs", ignoreCase = true)
    }

    private fun transcribeElevenLabs(file: File): String {
        val fields = linkedMapOf(
            "model_id" to config.transcriptionModel.ifBlank { "scribe_v2" },
            "tag_audio_events" to "false",
        )
        if (config.targetLanguageCode.isNotBlank() && config.targetLanguageCode != "auto") {
            fields["language_code"] = config.targetLanguageCode
        }
        val json = postMultipart(
            endpoint = "https://api.elevenlabs.io/v1/speech-to-text",
            headers = mapOf("xi-api-key" to config.apiKey),
            fields = fields,
            fileField = "file",
            file = file,
        )
        val text = json.optString("text").trim()
        if (text.isNotEmpty()) return text
        val transcripts = json.optJSONArray("transcripts")
        if (transcripts != null) {
            val joined = buildString {
                for (i in 0 until transcripts.length()) {
                    val item = transcripts.optJSONObject(i) ?: continue
                    val part = item.optString("text").trim()
                    if (part.isNotEmpty()) {
                        if (isNotEmpty()) append("\n")
                        append(part)
                    }
                }
            }
            if (joined.isNotEmpty()) return joined
        }
        throw IllegalStateException("Transcription returned empty text")
    }

    private fun transcribeOpenAi(file: File): String {
        val json = postMultipart(
            endpoint = "https://api.openai.com/v1/audio/transcriptions",
            headers = mapOf("Authorization" to "Bearer ${config.apiKey}"),
            fields = linkedMapOf(
                "model" to config.transcriptionModel.ifBlank { "gpt-transcribe" },
                "response_format" to "json",
            ),
            fileField = "file",
            file = file,
        )
        return json.optString("text").trim().ifBlank {
            throw IllegalStateException("Transcription returned empty text")
        }
    }

    private fun transcribeXai(file: File): String {
        val configuredModel = config.transcriptionModel
        val model = if (configuredModel.isBlank() || configuredModel == "xai-stt") {
            "grok-voice-transcribe-2.0"
        } else {
            configuredModel
        }
        val json = postMultipart(
            endpoint = "https://api.x.ai/v1/stt",
            headers = mapOf("Authorization" to "Bearer ${config.apiKey}"),
            fields = linkedMapOf(
                "model" to model,
                "format" to "false",
            ),
            fileField = "file",
            file = file,
        )
        return json.optString("text").trim().ifBlank {
            throw IllegalStateException("Transcription returned empty text")
        }
    }

    private fun transcribeLocalAi(file: File): String {
        val fields = linkedMapOf(
            "model" to config.transcriptionModel.ifBlank { "whisper-1" },
            "response_format" to "json",
        )
        if (config.targetLanguageCode.isNotBlank() && config.targetLanguageCode != "auto") {
            fields["language"] = config.targetLanguageCode
        }
        val json = postMultipart(
            endpoint = config.localAiWhisperUrl.ifBlank {
                throw IllegalStateException("Local AI Whisper URL is not configured")
            },
            headers = emptyMap(),
            fields = fields,
            fileField = "file",
            file = file,
        )
        return json.optString("text").trim().ifBlank {
            throw IllegalStateException("Transcription returned empty text")
        }
    }

    private fun preflightLocalAiWhisper() {
        val endpoint = config.localAiWhisperUrl.ifBlank {
            throw IllegalStateException("Local AI Whisper URL is not configured")
        }
        val health = originEndpoint(endpoint, "/health")
        try {
            requestStatus(health, "GET", 1_500, 1_500, allowClientError = false)
            return
        } catch (e: Exception) {
            if (e.message?.contains("404") != true && e.message?.contains("405") != true) {
                throw e
            }
        }
        requestStatus(endpoint, "HEAD", 1_500, 1_500, allowClientError = true)
    }

    private fun preflightLocalAiLlm() {
        val endpoint = config.localAiLlmUrl.ifBlank {
            throw IllegalStateException("Local AI LLM URL is not configured")
        }
        val model = config.formattingModel.ifBlank { DEFAULT_LOCAL_AI_FORMATTING_MODEL }
        val body = requestText(
            endpoint = originEndpoint(endpoint, "/api/tags"),
            method = "GET",
            connectTimeoutMs = 1_500,
            readTimeoutMs = 1_500,
        )
        if (!ollamaModelExists(body, model)) {
            throw IllegalStateException("Local AI model \"$model\" was not found in Ollama. Pull it or change the model.")
        }
    }

    private fun transcribeGemini(file: File): String {
        val upload = postBytes(
            endpoint = "https://generativelanguage.googleapis.com/upload/v1beta/files?key=${config.apiKey}",
            headers = mapOf(
                "Content-Type" to mimeType(file),
                "X-Goog-Upload-Protocol" to "raw",
                "X-Goog-Upload-File-Name" to file.name,
            ),
            bytes = file.readBytes(),
        )
        val fileObject = upload.optJSONObject("file") ?: upload
        val fileUri = fileObject.optString("uri").ifBlank {
            val name = fileObject.optString("name")
            if (name.isBlank()) {
                throw IllegalStateException("Gemini upload returned no file URI")
            }
            "https://generativelanguage.googleapis.com/v1beta/$name"
        }

        val model = effectiveGeminiTranscriptionModel(config.transcriptionModel)
        if (isGeminiDedicatedTranscribe(model)) {
            val body = JSONObject()
                .put("model", model)
                .put(
                    "input",
                    JSONArray().put(
                        JSONObject()
                            .put("type", "audio")
                            .put("uri", fileUri)
                            .put("mime_type", mimeType(file)),
                    ),
                )
                .put(
                    "generation_config",
                    JSONObject().put(
                        "transcription_config",
                        JSONObject()
                            .put(
                                "mode",
                                JSONObject()
                                    .put("type", "verbatim")
                                    .put("diarization_mode", "speaker"),
                            ),
                    ),
                )
            val json = postJson(
                endpoint = "https://generativelanguage.googleapis.com/v1beta/interactions",
                headers = mapOf(
                    "Content-Type" to "application/json",
                    "x-goog-api-key" to config.apiKey,
                ),
                body = body,
            )
            return extractGeminiInteractionsText(json).ifBlank {
                throw IllegalStateException("Transcription returned empty text")
            }
        }

        val parts = JSONArray()
            .put(JSONObject().put("text", "Transcribe the following audio accurately. Auto-detect the spoken language and return only the raw transcript text without any extra words."))
            .put(
                JSONObject().put(
                    "fileData",
                    JSONObject()
                        .put("fileUri", fileUri)
                        .put("mimeType", mimeType(file)),
                ),
            )
        val body = JSONObject()
            .put(
                "contents",
                JSONArray().put(
                    JSONObject()
                        .put("role", "user")
                        .put("parts", parts),
                ),
            )
            .put(
                "generationConfig",
                JSONObject().put(
                    "thinkingConfig",
                    JSONObject().put("thinkingBudget", 0),
                ),
            )
        val json = postJson(
            endpoint = "https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=${config.apiKey}",
            headers = mapOf("Content-Type" to "application/json"),
            body = body,
        )
        return extractGeminiText(json).ifBlank {
            throw IllegalStateException("Transcription returned empty text")
        }
    }

    private fun isGeminiDedicatedTranscribe(model: String): Boolean {
        val id = model.trim().lowercase().removePrefix("models/")
        return id == "gemini-transcribe-1" || id == "gemini-3.5-transcribe"
    }

    private fun extractGeminiInteractionsText(json: JSONObject): String {
        val output = json.optString("output_text").trim()
        if (output.isNotBlank()) return output
        val texts = mutableListOf<String>()
        val steps = json.optJSONArray("steps")
        if (steps != null) {
            for (i in 0 until steps.length()) {
                val content = steps.optJSONObject(i)?.optJSONArray("content") ?: continue
                for (j in 0 until content.length()) {
                    val text = content.optJSONObject(j)?.optString("text").orEmpty().trim()
                    if (text.isNotBlank()) texts.add(text)
                }
            }
        }
        if (texts.isEmpty()) {
            val outputs = json.optJSONArray("outputs") ?: json.optJSONArray("output")
            if (outputs != null) for (i in 0 until outputs.length()) {
                val text = outputs.optJSONObject(i)?.optString("text").orEmpty().trim()
                if (text.isNotBlank()) texts.add(text)
            }
            val single = json.optJSONObject("output")?.optString("text").orEmpty().trim()
            if (single.isNotBlank()) texts.add(single)
        }
        return texts.joinToString("\n").trim()
    }

    private fun chatCompletions(
        endpoint: String,
        includeReasoning: Boolean,
        systemPrompt: String,
        userPrompt: String,
    ): String {
        val messages = JSONArray()
            .put(JSONObject().put("role", "system").put("content", systemPrompt))
            .put(JSONObject().put("role", "user").put("content", userPrompt))
        val body = JSONObject()
            .put("model", if (config.provider == "openai") effectiveOpenAiFormattingModel(config.formattingModel) else config.formattingModel)
            .put("messages", messages)
        if (includeReasoning && config.reasoningEffort.isNotBlank()) {
            body.put("reasoning_effort", config.reasoningEffort)
        }
        val json = postJson(
            endpoint = endpoint,
            headers = mapOf(
                "Authorization" to "Bearer ${config.apiKey}",
                "Content-Type" to "application/json",
            ),
            body = body,
        )
        val choices = json.optJSONArray("choices")
        val content = choices
            ?.optJSONObject(0)
            ?.optJSONObject("message")
            ?.optString("content")
            .orEmpty()
            .trim()
        if (content.isBlank()) throw IllegalStateException("AI rewrite returned empty text")
        return content
    }

    private fun chatLocalAi(systemPrompt: String, userPrompt: String): String {
        val messages = JSONArray()
            .put(JSONObject().put("role", "system").put("content", systemPrompt))
            .put(JSONObject().put("role", "user").put("content", userPrompt))
        val body = JSONObject()
            .put("model", config.formattingModel.ifBlank { DEFAULT_LOCAL_AI_FORMATTING_MODEL })
            .put("stream", false)
            .put("think", false)
            .put("messages", messages)
        val json = postJson(
            endpoint = config.localAiLlmUrl.ifBlank {
                throw IllegalStateException("Local AI LLM URL is not configured")
            },
            headers = mapOf("Content-Type" to "application/json"),
            body = body,
        )
        val content = json.optJSONObject("message")
            ?.optString("content")
            .orEmpty()
            .trim()
        if (content.isBlank()) throw IllegalStateException("AI rewrite returned empty text")
        return content
    }

    private fun chatAnthropic(systemPrompt: String, userPrompt: String): String {
        val body = JSONObject()
            .put("model", config.formattingModel)
            .put("max_tokens", 4096)
            .put("system", systemPrompt)
            .put("messages", JSONArray().put(
                JSONObject().put("role", "user").put("content", userPrompt),
            ))
        val json = postJson(
            endpoint = "https://api.anthropic.com/v1/messages",
            headers = mapOf(
                "x-api-key" to config.apiKey,
                "anthropic-version" to "2023-06-01",
                "Content-Type" to "application/json",
            ),
            body = body,
        )
        if (json.optString("stop_reason") != "end_turn") {
            throw IllegalStateException("Claude did not complete the answer. No partial result was used.")
        }
        val content = json.optJSONArray("content") ?: throw IllegalStateException("AI rewrite returned empty text")
        val text = buildString {
            for (i in 0 until content.length()) {
                val part = content.optJSONObject(i) ?: continue
                if (part.optString("type") == "text") append(part.optString("text"))
            }
        }.trim()
        if (text.isBlank()) throw IllegalStateException("AI rewrite returned empty text")
        return text
    }

    private fun chatGemini(systemPrompt: String, userPrompt: String): String {
        val model = effectiveGeminiFormattingModel(config.formattingModel)
        val body = buildGeminiFormattingRequest(model, systemPrompt, userPrompt)
        val json = postJson(
            endpoint = "https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=${config.apiKey}",
            headers = mapOf("Content-Type" to "application/json"),
            body = body,
        )
        if (model == "gemini-4-carbon" &&
            json.optJSONArray("candidates")?.optJSONObject(0)?.optString("finishReason") != "STOP"
        ) {
            throw IllegalStateException("Gemini did not complete the answer. No partial result was used.")
        }
        val text = extractGeminiText(json, allParts = model == "gemini-4-carbon").trim()
        if (text.isBlank()) throw IllegalStateException("AI rewrite returned empty text")
        return text
    }

    private fun postJson(
        endpoint: String,
        headers: Map<String, String>,
        body: JSONObject,
        connectTimeoutMs: Int = 30_000,
        readTimeoutMs: Int = 120_000,
    ): JSONObject {
        val bytes = body.toString().toByteArray(Charsets.UTF_8)
        return requestJson(endpoint, "POST", headers, bytes, connectTimeoutMs, readTimeoutMs)
    }

    private fun postBytes(endpoint: String, headers: Map<String, String>, bytes: ByteArray): JSONObject {
        return requestJson(endpoint, "POST", headers, bytes, 30_000, 120_000)
    }

    private fun requestJson(
        endpoint: String,
        method: String,
        headers: Map<String, String>,
        bytes: ByteArray,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
    ): JSONObject {
        requireConsent()
        val connection = connectionFactory(URL(endpoint)).apply {
            requestMethod = method
            connectTimeout = connectTimeoutMs
            readTimeout = readTimeoutMs
            doOutput = true
            headers.forEach { (key, value) -> setRequestProperty(key, value) }
        }
        connection.outputStream.use { it.write(bytes) }
        return readJson(connection)
    }

    private fun requestText(
        endpoint: String,
        method: String,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
    ): String {
        requireConsent()
        val connection = (URL(endpoint).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = connectTimeoutMs
            readTimeout = readTimeoutMs
            doOutput = false
        }
        val status = connection.responseCode
        val stream = if (status in 200..299) connection.inputStream else connection.errorStream
        val body = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
        if (status !in 200..299) {
            throw IllegalStateException(apiErrorMessage(body).ifBlank { "Request failed ($status)" })
        }
        return body
    }

    private fun requestStatus(
        endpoint: String,
        method: String,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
        allowClientError: Boolean,
    ) {
        requireConsent()
        val connection = (URL(endpoint).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = connectTimeoutMs
            readTimeout = readTimeoutMs
            doOutput = false
        }
        val status = connection.responseCode
        if (status == 401 || status == 403 || status >= 500 || (!allowClientError && status !in 200..299)) {
            throw IllegalStateException("Request failed ($status)")
        }
    }

    private fun postMultipart(
        endpoint: String,
        headers: Map<String, String>,
        fields: LinkedHashMap<String, String>,
        fileField: String,
        file: File,
        connectTimeoutMs: Int = 30_000,
        readTimeoutMs: Int = 180_000,
    ): JSONObject {
        requireConsent()
        val boundary = "EchoScribeBoundary${System.currentTimeMillis()}"
        val connection = connectionFactory(URL(endpoint)).apply {
            requestMethod = "POST"
            connectTimeout = connectTimeoutMs
            readTimeout = readTimeoutMs
            doOutput = true
            setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
            headers.forEach { (key, value) -> setRequestProperty(key, value) }
        }

        BufferedOutputStream(connection.outputStream).use { output ->
            fun write(value: String) = output.write(value.toByteArray(Charsets.UTF_8))
            fields.forEach { (name, value) ->
                write("--$boundary\r\n")
                write("Content-Disposition: form-data; name=\"$name\"\r\n\r\n")
                write("$value\r\n")
            }
            write("--$boundary\r\n")
            write("Content-Disposition: form-data; name=\"$fileField\"; filename=\"${file.name}\"\r\n")
            write("Content-Type: ${mimeType(file)}\r\n\r\n")
            file.inputStream().use { input -> input.copyTo(output) }
            write("\r\n--$boundary--\r\n")
        }
        return readJson(connection)
    }

    private fun readJson(connection: HttpURLConnection): JSONObject {
        val status = connection.responseCode
        val stream = if (status in 200..299) connection.inputStream else connection.errorStream
        val body = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
        if (status !in 200..299) {
            throw IllegalStateException(apiErrorMessage(body).ifBlank { "Request failed ($status)" })
        }
        return JSONObject(body)
    }

    private fun apiErrorMessage(body: String): String {
        return try {
            val json = JSONObject(body)
            val detail = json.opt("detail")
            when (detail) {
                is JSONObject -> detail.optString("message")
                is String -> detail
                is org.json.JSONArray -> buildString {
                    for (i in 0 until detail.length()) {
                        val item = detail.optJSONObject(i) ?: continue
                        val msg = item.optString("msg").ifBlank { item.optString("message") }
                        if (msg.isNotBlank()) {
                            if (isNotEmpty()) append("; ")
                            append(msg)
                        }
                    }
                }
                else -> ""
            }.ifBlank {
                json.optJSONObject("error")?.optString("message")
                    ?: json.optString("message")
            }
        } catch (_: Exception) {
            body.take(200)
        }
    }

    private fun extractGeminiText(json: JSONObject, allParts: Boolean = false): String {
        val candidates = json.optJSONArray("candidates") ?: return ""
        val content = candidates.optJSONObject(0)?.optJSONObject("content") ?: return ""
        val parts = content.optJSONArray("parts") ?: return ""
        val chunks = mutableListOf<String>()
        for (i in 0 until parts.length()) {
            val part = parts.optJSONObject(i) ?: continue
            if (part.has("thought") && part.optBoolean("thought")) continue
            val text = part.optString("text").trim()
            if (text.isNotEmpty()) {
                if (!allParts) return text
                chunks.add(text)
            }
        }
        return chunks.joinToString("\n")
    }

    private fun mimeType(file: File): String {
        return when (file.extension.lowercase()) {
            "m4a" -> "audio/m4a"
            "mp3" -> "audio/mpeg"
            "wav" -> "audio/wav"
            "webm" -> "audio/webm"
            "ogg", "oga", "opus" -> "audio/ogg"
            else -> "application/octet-stream"
        }
    }

    private fun originEndpoint(endpoint: String, path: String): String {
        val url = URL(endpoint)
        return URL(url.protocol, url.host, url.port, path).toString()
    }

    private fun ollamaModelExists(body: String, expectedModel: String): Boolean {
        val models = JSONObject(body).optJSONArray("models") ?: return false
        for (index in 0 until models.length()) {
            val item = models.optJSONObject(index) ?: continue
            if (item.optString("name") == expectedModel || item.optString("model") == expectedModel) {
                return true
            }
        }
        return false
    }

}
