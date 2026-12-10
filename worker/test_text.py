"""Checks that stay true without a microphone: replacements, and invented text on silence."""
import importlib.util
import unittest
from pathlib import Path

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


if __name__ == "__main__":
    unittest.main()
