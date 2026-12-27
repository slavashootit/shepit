"""Checks that stay true without a microphone or a network: replacements, invented text on silence,
and what we accept back from the language model."""
import importlib.util
import io
import json
import unittest
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location(
    "shepit_worker", Path(__file__).with_name("shepit_worker.py")
)
worker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)


class TextTests(unittest.TestCase):
    def test_replacement_keeps_the_rest_of_the_sentence(self):
        text = worker.apply_replacements_and_format(
            "відкрий гітхаб і подивись",
            [{"from": "гітхаб", "to": "GitHub"}],
            autocapitalize=True,
        )
        self.assertEqual(text, "Відкрий GitHub і подивись")

    def test_replacement_does_not_eat_a_longer_word(self):
        text = worker.apply_replacements_and_format(
            "гітхабі ще рано",
            [{"from": "гітхаб", "to": "GitHub"}],
            autocapitalize=False,
        )
        self.assertEqual(text, "гітхабі ще рано")

    def test_known_junk_on_silence_is_dropped(self):
        self.assertTrue(worker.is_hallucination("Дякую за перегляд!"))
        self.assertTrue(worker.is_hallucination("Thanks for watching."))

    def test_a_real_short_yes_is_kept(self):
        self.assertFalse(worker.is_hallucination("Так."))
        self.assertFalse(worker.groq_invented(["так"], "Так.", peak=0.2))

    def test_quiet_clip_does_not_grow_into_a_sentence(self):
        self.assertTrue(
            worker.groq_invented(
                ["так"],
                "Добрий день, я хотів би замовити доставку на четвер",
                peak=0.02,
            )
        )

    def test_a_partial_ultra_file_does_not_count_as_ready(self):
        self.assertFalse(worker.ultra_ready("/no/such/folder"))

    def test_quiet_blip_uses_key_hold_not_the_longer_file(self):
        # 0.2 s on the key, plus the tail, makes a 0.5 s file. The blip clock stays at 0.2 s.
        self.assertAlmostEqual(worker.blip_seconds(200, 0.5), 0.2)
        self.assertAlmostEqual(worker.blip_seconds(None, 0.5), 0.5)

    def test_a_loud_correction_of_one_word_is_kept(self):
        self.assertFalse(
            worker.groq_invented(
                ["відкрий", "гітхаб"],
                "відкрий GitHub",
                peak=0.3,
            )
        )


class LineBreakTests(unittest.TestCase):
    """What the author asked to put on a new line must still be there when the text is pasted."""

    @staticmethod
    def dictate(said):
        return worker.apply_replacements_and_format(
            worker.apply_voice_commands_and_smart_formatting(said), [], autocapitalize=True)

    def test_new_line_and_new_paragraph(self):
        self.assertEqual(self.dictate("купи молоко новий рядок купи хліб"), "Купи молоко\nкупи хліб")
        self.assertEqual(self.dictate("Дякую. Новий абзац. Тепер про зйомку."), "Дякую.\n\nТепер про зйомку.")

    def test_punctuation_the_recognizer_puts_around_a_command_goes_with_it(self):
        self.assertEqual(self.dictate("Купи молоко. Новий рядок. Купи хліб."), "Купи молоко.\nКупи хліб.")
        self.assertEqual(self.dictate("Купи молоко, з нового рядка, купи хліб"), "Купи молоко\nкупи хліб")

    def test_dictated_bullets(self):
        self.assertEqual(
            self.dictate("Список покупок: перший пункт молоко, новий пункт хліб, наступний пункт, сир"),
            "Список покупок:\n- молоко\n- хліб\n- сир")

    def test_first_item_alone_is_ordinary_speech(self):
        self.assertEqual(self.dictate("Перший пункт, третій і четвертий"), "Перший пункт, третій і четвертий")

    def test_breaks_nobody_dictated_do_not_appear(self):
        self.assertEqual(self.dictate("перше\n речення   і друге"), "Перше речення і друге")

    def test_a_list_from_the_model_keeps_its_lines(self):
        self.assertEqual(
            worker.apply_replacements_and_format(
                "Завдання:  \n- відкрити гітхаб\n  - перевірити   збірку\n\n\n\nГотово",
                [{"from": "гітхаб", "to": "GitHub"}], autocapitalize=True),
            "Завдання:\n- відкрити GitHub\n  - перевірити збірку\n\nГотово")


class FakeProviders:
    """Stands in for urlopen: every model repeats the dictation, cut at its token limit like the real ones."""

    CHARS_PER_TOKEN = 2.5  # Ukrainian on the models we use, roughly

    def __init__(self, room=None, thinking=0):
        self.room = room  # overrides the limit we asked for
        self.thinking = thinking
        self.asked = []

    def __call__(self, req, timeout=None):
        body = json.loads(req.data)
        if "googleapis" in req.full_url:
            self.asked.append(("gemini", None))
            said = self._said(body["contents"][0]["parts"][0]["text"])
            text, cut = self._cut(said, self.room)
            answer = {"candidates": [{"content": {"parts": [{"text": text}]},
                                      "finishReason": "MAX_TOKENS" if cut else "STOP"}]}
        else:
            limit = body.get("max_completion_tokens") or body.get("max_tokens")
            self.asked.append((body["model"], limit))
            thinking = self.thinking if "gpt-oss" in body["model"] else 0
            said = self._said(body["messages"][1]["content"])
            text, cut = self._cut(said, (self.room or limit) - thinking)
            answer = {"choices": [{"message": {"content": text}, "finish_reason": "length" if cut else "stop"}]}
        return io.BytesIO(json.dumps(answer).encode("utf-8"))

    @staticmethod
    def _said(wrapped):
        return worker.strip_dictation_tags(wrapped)

    def _cut(self, text, tokens):
        room = len(text) if tokens is None else max(0, int(tokens * self.CHARS_PER_TOKEN))
        return text[:room], len(text) > room


class CleanupTests(unittest.TestCase):
    # About six minutes of speech
    LONG = " ".join(f"Це речення номер {i}, у якому я спокійно розповідаю про зйомку." for i in range(120)) + " Оце і є кінець."

    def clean(self, text, fake, mode="clean", keys=("groq",), **kw):
        with mock.patch.object(worker, "read_key", lambda name, env_var="": "test" if name in keys else ""), \
                mock.patch.object(worker.urllib.request, "urlopen", fake):
            return worker.apply_llm_postprocess(text, mode, **kw)

    def test_a_long_dictation_keeps_its_end(self):
        out, status = self.clean(self.LONG, FakeProviders())
        self.assertEqual(status, "applied")
        self.assertTrue(out.endswith("Оце і є кінець."), out[-60:])

    def test_a_cut_off_answer_is_never_inserted(self):
        fake = FakeProviders(room=500)
        out, status = self.clean(self.LONG, fake, keys=("groq", "gemini"))
        self.assertEqual((out, status), (self.LONG, "failed"))
        self.assertEqual(len(fake.asked), len(worker.GROQ_LLM_MODELS) + len(worker.GEMINI_LLM_MODELS))

    def test_a_cut_off_translation_is_not_inserted_either(self):
        out, status = self.clean(self.LONG, FakeProviders(room=500), mode="translate_en")
        self.assertEqual((out, status), (self.LONG, "failed"))

    def test_reasoning_does_not_eat_the_room_for_the_text(self):
        with mock.patch.object(worker, "GROQ_LLM_MODELS", [m for m in worker.GROQ_LLM_MODELS if "gpt-oss" in m[0]]):
            out, status = self.clean(self.LONG, FakeProviders(thinking=1000))
        self.assertEqual((out, status), (self.LONG, "applied"))

    def test_list_numbers_are_formatting_not_new_words(self):
        said = "перше молоко друге хліб третє сир"
        listed = "1. Молоко\n2. Хліб\n3. Сир"
        self.assertEqual(worker.finalize_llm_output(said, listed, "clean"), (listed, "applied"))
        self.assertFalse(worker.looks_like_answer("зустріч о п'ятнадцятій тридцять", "Зустріч о 15:30"))
        self.assertFalse(worker.looks_like_answer("двадцять п'ять", "25"))

    def test_an_answer_is_still_caught(self):
        self.assertTrue(worker.looks_like_answer(
            "напиши мені вірш про осінь", "Осіннє листя золотом горить, холодний вітер гонить хмари вдаль"))
        self.assertTrue(worker.looks_like_answer("скільки буде сім помножити на вісім", "56"))
        self.assertTrue(worker.looks_like_answer("привіт", ""))


if __name__ == "__main__":
    unittest.main()
