from __future__ import annotations

import unittest
from pathlib import Path
from unittest.mock import patch

from echoscribe.http_client import HttpResponse
from echoscribe.providers import GeminiProvider, build_gemini_interactions_request, is_gemini_dedicated_transcribe_model


class GeminiInteractionsRequestTests(unittest.TestCase):
    def test_auto_language_omits_language_hints_and_language_codes(self) -> None:
        body = build_gemini_interactions_request(
            model="gemini-transcribe-1",
            file_uri="https://example.invalid/file",
            mime_type="audio/mp4",
        )
        config = body["generation_config"]["transcription_config"]
        self.assertNotIn("language_hints", config)
        self.assertNotIn("language_codes", config)
        self.assertEqual(
            config["mode"],
            {"type": "verbatim", "diarization_mode": "speaker"},
        )

    def test_explicit_language_uses_language_codes(self) -> None:
        body = build_gemini_interactions_request(
            model="gemini-transcribe-1",
            file_uri="https://example.invalid/file",
            mime_type="audio/wav",
            language="de-DE",
        )
        config = body["generation_config"]["transcription_config"]
        self.assertEqual(config["language_codes"], ["de-DE"])
        self.assertNotIn("language_hints", config)

    def test_dedicated_model_routing(self) -> None:
        self.assertTrue(is_gemini_dedicated_transcribe_model("gemini-transcribe-1"))
        self.assertTrue(is_gemini_dedicated_transcribe_model("gemini-3.5-transcribe"))
        self.assertFalse(is_gemini_dedicated_transcribe_model("gemini-transcribe-live-1"))

    def test_new_model_uses_interactions_with_uploaded_audio(self) -> None:
        provider = GeminiProvider("example-key")
        response = HttpResponse(200, b'{"steps": [{"content": [{"text": "Hallo Welt"}]}]}', {})
        with (
            patch.object(provider, "_upload_file", return_value={"uri": "https://example.invalid/audio"}),
            patch("echoscribe.providers.http_post_json", return_value=response) as post,
            patch("echoscribe.providers.post_json") as generate_content,
        ):
            result = provider.transcribe(Path("speech.wav"), "gemini-transcribe-1")
        self.assertEqual(result, "Hallo Welt")
        self.assertEqual(post.call_args.args[0], provider.interactions_endpoint)
        self.assertEqual(post.call_args.kwargs["body"]["model"], "gemini-transcribe-1")
        self.assertEqual(post.call_args.kwargs["body"]["input"][0]["uri"], "https://example.invalid/audio")
        generate_content.assert_not_called()
