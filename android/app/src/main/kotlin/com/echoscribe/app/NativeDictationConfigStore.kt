package com.echoscribe.app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class NativeDictationConfig(
    val floatingEnabled: Boolean,
    val provider: String,
    val brandName: String,
    val apiKey: String,
    val targetLanguageCode: String,
    val dictationPrompt: String,
    val transcriptionModel: String,
    val formattingModel: String,
    val reasoningEffort: String,
    val supportsDictation: Boolean,
    val localAiLlmUrl: String,
    val localAiWhisperUrl: String,
    val floatingSttProvider: String? = null,
    val floatingSttBrandName: String? = null,
    val floatingSttApiKey: String? = null,
    val floatingSttModel: String? = null,
    val floatingSttSupportsDictation: Boolean? = null,
    val floatingLlmProvider: String? = null,
    val floatingLlmBrandName: String? = null,
    val floatingLlmApiKey: String? = null,
    val floatingLlmModel: String? = null,
    val floatingLlmReasoningEffort: String? = null,
    val floatingPostprocessEnabled: Boolean? = null,
    val floatingLocalAiLlmUrl: String? = null,
    val floatingLocalAiWhisperUrl: String? = null,
) {
    fun isReadyForFloatingDictation(): Boolean {
        val stt = floatingTranscriptionConfig()
        val sttReady = stt.supportsDictation && if (stt.provider == "localAi") {
            stt.localAiWhisperUrl.isNotBlank()
        } else {
            stt.provider != "anthropic" && stt.apiKey.isNotBlank()
        }
        if (!floatingEnabled || !sttReady) return false
        if (!shouldPostprocessFloating()) return true
        val llm = floatingFormattingConfig()
        return llm.provider != "elevenLabs" &&
            llm.formattingModel.isNotBlank() &&
            (if (llm.provider == "localAi") llm.localAiLlmUrl.isNotBlank() else llm.apiKey.isNotBlank())
    }

    fun floatingTranscriptionConfig(): NativeDictationConfig = copy(
        provider = floatingSttProvider ?: provider,
        brandName = floatingSttBrandName ?: brandName,
        apiKey = floatingSttApiKey ?: apiKey,
        transcriptionModel = floatingSttModel ?: transcriptionModel,
        supportsDictation = floatingSttSupportsDictation ?: supportsDictation,
        localAiLlmUrl = floatingLocalAiLlmUrl ?: localAiLlmUrl,
        localAiWhisperUrl = floatingLocalAiWhisperUrl ?: localAiWhisperUrl,
    )

    fun floatingFormattingConfig(): NativeDictationConfig = copy(
        provider = floatingLlmProvider ?: provider,
        brandName = floatingLlmBrandName ?: brandName,
        apiKey = floatingLlmApiKey ?: apiKey,
        formattingModel = floatingLlmModel ?: formattingModel,
        reasoningEffort = floatingLlmReasoningEffort ?: reasoningEffort,
        localAiLlmUrl = floatingLocalAiLlmUrl ?: localAiLlmUrl,
        localAiWhisperUrl = floatingLocalAiWhisperUrl ?: localAiWhisperUrl,
    )

    fun shouldPostprocessFloating(): Boolean = floatingPostprocessEnabled
        ?: !provider.equals("elevenLabs", ignoreCase = true)

}

class NativeDictationConfigStore(private val context: Context) {
    private val prefs = context.getSharedPreferences("floating_dictation_secure", Context.MODE_PRIVATE)

    fun save(args: Map<*, *>) {
        val previous = memory ?: loadFromDisk()
        val next = snapshotFrom(previous, args)
        val editor = prefs.edit()
        fun put(key: String, value: String, old: String?) {
            if (old != null && old == value) return
            write(editor, key, value)
        }
        if (args.containsKey("floatingEnabled")) {
            put(
                "floatingEnabled",
                if (next.floatingEnabled) "1" else "0",
                previous?.let { if (it.floatingEnabled) "1" else "0" },
            )
        }
        put("provider", next.provider, previous?.provider)
        put("brandName", next.brandName, previous?.brandName)
        put("apiKey", next.apiKey, previous?.apiKey)
        put("targetLanguageCode", next.targetLanguageCode, previous?.targetLanguageCode)
        put("dictationPrompt", next.dictationPrompt, previous?.dictationPrompt)
        put("transcriptionModel", next.transcriptionModel, previous?.transcriptionModel)
        put("formattingModel", next.formattingModel, previous?.formattingModel)
        put("reasoningEffort", next.reasoningEffort, previous?.reasoningEffort)
        put(
            "supportsDictation",
            if (next.supportsDictation) "1" else "0",
            previous?.let { if (it.supportsDictation) "1" else "0" },
        )
        put("localAiLlmUrl", next.localAiLlmUrl, previous?.localAiLlmUrl)
        put("localAiWhisperUrl", next.localAiWhisperUrl, previous?.localAiWhisperUrl)
        for (key in listOf(
            "floatingSttProvider", "floatingSttBrandName", "floatingSttApiKey", "floatingSttModel",
            "floatingSttSupportsDictation", "floatingLlmProvider", "floatingLlmBrandName",
            "floatingLlmApiKey", "floatingLlmModel", "floatingLlmReasoningEffort", "floatingPostprocessEnabled",
            "floatingLocalAiLlmUrl", "floatingLocalAiWhisperUrl",
        )) {
            if (args.containsKey(key)) put(key, args[key].toString(), null)
        }
        editor.apply()
        memory = next
    }

    fun peek(): NativeDictationConfig? = memory

    fun load(): NativeDictationConfig? {
        memory?.let { return it }
        return loadFromDisk()?.also { memory = it }
    }

    private fun loadFromDisk(): NativeDictationConfig? {
        val provider = read("provider") ?: return null
        return NativeDictationConfig(
            floatingEnabled = read("floatingEnabled") != "0",
            provider = provider,
            brandName = read("brandName").orEmpty(),
            apiKey = read("apiKey").orEmpty(),
            targetLanguageCode = read("targetLanguageCode").ifBlankOrNull("auto"),
            dictationPrompt = read("dictationPrompt").dictationPromptOrDefault(),
            transcriptionModel = read("transcriptionModel").orEmpty(),
            formattingModel = read("formattingModel").orEmpty(),
            reasoningEffort = read("reasoningEffort").orEmpty(),
            supportsDictation = read("supportsDictation") == "1",
            localAiLlmUrl = read("localAiLlmUrl").orEmpty(),
            localAiWhisperUrl = read("localAiWhisperUrl").orEmpty(),
            floatingSttProvider = read("floatingSttProvider"),
            floatingSttBrandName = read("floatingSttBrandName"),
            floatingSttApiKey = read("floatingSttApiKey"),
            floatingSttModel = read("floatingSttModel"),
            floatingSttSupportsDictation = read("floatingSttSupportsDictation")?.toBooleanStrictOrNull(),
            floatingLlmProvider = read("floatingLlmProvider"),
            floatingLlmBrandName = read("floatingLlmBrandName"),
            floatingLlmApiKey = read("floatingLlmApiKey"),
            floatingLlmModel = read("floatingLlmModel"),
            floatingLlmReasoningEffort = read("floatingLlmReasoningEffort"),
            floatingPostprocessEnabled = read("floatingPostprocessEnabled")?.toBooleanStrictOrNull(),
            floatingLocalAiLlmUrl = read("floatingLocalAiLlmUrl"),
            floatingLocalAiWhisperUrl = read("floatingLocalAiWhisperUrl"),
        )
    }

    private fun snapshotFrom(previous: NativeDictationConfig?, args: Map<*, *>): NativeDictationConfig {
        fun flag(key: String, current: Boolean): Boolean {
            return if (args.containsKey(key)) args[key] != false else current
        }
        return NativeDictationConfig(
            floatingEnabled = flag("floatingEnabled", previous?.floatingEnabled ?: true),
            provider = args["provider"]?.toString() ?: previous?.provider.orEmpty(),
            brandName = args["brandName"]?.toString() ?: previous?.brandName.orEmpty(),
            apiKey = args["apiKey"]?.toString() ?: previous?.apiKey.orEmpty(),
            targetLanguageCode = args["targetLanguageCode"]?.toString()
                ?: previous?.targetLanguageCode
                ?: "auto",
            dictationPrompt = args["dictationPrompt"]?.toString()
                ?: previous?.dictationPrompt
                ?: defaultDictationPrompt,
            transcriptionModel = args["transcriptionModel"]?.toString()
                ?: previous?.transcriptionModel.orEmpty(),
            formattingModel = args["formattingModel"]?.toString()
                ?: previous?.formattingModel.orEmpty(),
            reasoningEffort = args["reasoningEffort"]?.toString()
                ?: previous?.reasoningEffort.orEmpty(),
            supportsDictation = if (args.containsKey("supportsDictation")) {
                args["supportsDictation"] == true
            } else {
                previous?.supportsDictation == true
            },
            localAiLlmUrl = args["localAiLlmUrl"]?.toString() ?: previous?.localAiLlmUrl.orEmpty(),
            localAiWhisperUrl = args["localAiWhisperUrl"]?.toString()
                ?: previous?.localAiWhisperUrl.orEmpty(),
            floatingSttProvider = args["floatingSttProvider"]?.toString() ?: previous?.floatingSttProvider,
            floatingSttBrandName = args["floatingSttBrandName"]?.toString() ?: previous?.floatingSttBrandName,
            floatingSttApiKey = args["floatingSttApiKey"]?.toString() ?: previous?.floatingSttApiKey,
            floatingSttModel = args["floatingSttModel"]?.toString() ?: previous?.floatingSttModel,
            floatingSttSupportsDictation = args["floatingSttSupportsDictation"] as? Boolean ?: previous?.floatingSttSupportsDictation,
            floatingLlmProvider = args["floatingLlmProvider"]?.toString() ?: previous?.floatingLlmProvider,
            floatingLlmBrandName = args["floatingLlmBrandName"]?.toString() ?: previous?.floatingLlmBrandName,
            floatingLlmApiKey = args["floatingLlmApiKey"]?.toString() ?: previous?.floatingLlmApiKey,
            floatingLlmModel = args["floatingLlmModel"]?.toString() ?: previous?.floatingLlmModel,
            floatingLlmReasoningEffort = args["floatingLlmReasoningEffort"]?.toString() ?: previous?.floatingLlmReasoningEffort,
            floatingPostprocessEnabled = args["floatingPostprocessEnabled"] as? Boolean ?: previous?.floatingPostprocessEnabled,
            floatingLocalAiLlmUrl = args["floatingLocalAiLlmUrl"]?.toString() ?: previous?.floatingLocalAiLlmUrl,
            floatingLocalAiWhisperUrl = args["floatingLocalAiWhisperUrl"]?.toString() ?: previous?.floatingLocalAiWhisperUrl,
        )
    }

    private fun write(editor: android.content.SharedPreferences.Editor, key: String, value: String) {
        editor.putString(key, encrypt(value))
    }

    private fun read(key: String): String? {
        val encoded = prefs.getString(key, null) ?: return null
        return decrypt(encoded)
    }

    private fun encrypt(value: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val combined = cipher.iv + encrypted
        return Base64.encodeToString(combined, Base64.NO_WRAP)
    }

    private fun decrypt(encoded: String): String? {
        return try {
            val combined = Base64.decode(encoded, Base64.NO_WRAP)
            if (combined.size <= 12) return null
            val iv = combined.copyOfRange(0, 12)
            val encrypted = combined.copyOfRange(12, combined.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(encrypted), Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = keyStore.getEntry(keyAlias, null) as? KeyStore.SecretKeyEntry
        if (existing != null) return existing.secretKey

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun String?.ifBlankOrNull(fallback: String): String {
        return if (this == null || isBlank()) fallback else this
    }

    private fun String?.dictationPromptOrDefault(): String {
        val prompt = this?.trim().orEmpty()
        return if (prompt.isBlank() || isLegacyDefaultDictationPrompt(prompt)) {
            defaultDictationPrompt
        } else {
            prompt
        }
    }

    private fun isLegacyDefaultDictationPrompt(prompt: String): Boolean {
        return prompt.startsWith("Formatiere den folgenden") ||
            prompt.startsWith("Polish this dictated raw transcript") ||
            (prompt.startsWith("Clean up this dictated transcript for direct text input.") &&
                (prompt.contains("Add 0-2 fitting emojis only when natural.") ||
                    prompt.contains("Add 1-2 fitting emojis only when natural.") ||
                    prompt.contains("Add 1-2 fitting emojis when natural.")))
    }

    companion object {
        private const val keyAlias = "echoscribe_floating_dictation_config"
        private const val defaultDictationPrompt =
            "Rewrite this dictated transcript for direct text input. " +
                "Output in the same language as the input; for mixed or unclear input, use the dominant language. " +
                "Keep the core meaning, tone level, names, and numbers, but make it polite, respectful, and natural. " +
                "Remove filler words and speech artifacts. " +
                "Never preserve insults, profanity, slurs, threats, or aggressive wording; turn them into calm, friendly wording with the same intent. " +
                "Do not summarize. " +
                "For emails or lists, add clear paragraphs, line breaks, and bullets when implied. " +
                "Add 1-2 fitting emojis when natural. " +
                "Return only the final text."

        @Volatile
        private var memory: NativeDictationConfig? = null
    }
}
