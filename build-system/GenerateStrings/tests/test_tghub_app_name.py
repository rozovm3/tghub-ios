"""Tests for the texts in which the program is called TGHub (TGHubAppNameKeys.txt).

    python3 -m unittest discover -s build-system/GenerateStrings/tests
"""

import glob
import os
import re
import sys
import tempfile
import unittest

GENERATOR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROOT = os.path.dirname(os.path.dirname(GENERATOR))
sys.path.insert(0, GENERATOR)

import GenerateStrings as generator  # noqa: E402

PATTERN = re.compile(generator.TGHUB_ORIGINAL_NAME_PATTERN)
KEYS = generator.parse_tghub_app_name_keys(os.path.join(GENERATOR, 'TGHubAppNameKeys.txt'))
SOURCE = os.path.join(ROOT, 'Telegram', 'Telegram-iOS', 'en.lproj', 'Localizable.strings')
ENGLISH = {item['key']: item['value'] for item in generator.parse_strings(SOURCE)}


def shown(text, key):
    """As `+[TGHubAppName text:key:]`."""
    if key not in KEYS:
        return text
    matches = list(PATTERN.finditer(text))
    if KEYS[key]:
        matches = matches[-1:] if len(matches) > 1 else []
    for match in reversed(matches):
        text = text[:match.start()] + generator.TGHUB_APP_NAME + text[match.end():]
    return text


class AppNameTests(unittest.TestCase):
    def test_every_key_is_in_the_language_and_names_the_program(self):
        for key in KEYS:
            self.assertIn(key, ENGLISH)
            self.assertRegex(ENGLISH[key], '(?i)telegram', key)

    def test_the_english_texts(self):
        for key, last in KEYS.items():
            text = shown(ENGLISH[key], key)
            names = re.findall('Telegram|TELEGRAM', text)
            self.assertEqual(names, ['Telegram'] if last else [], key)
            self.assertIn('TGHub', text, key)
            self.assertEqual(re.findall(r'https?://\S+', text), re.findall(r'https?://\S+', ENGLISH[key]))
            self.assertEqual(re.findall(r'%(?:\d+\$)?[@d]', text), re.findall(r'%(?:\d+\$)?[@d]', ENGLISH[key]))

    def test_texts_about_the_service_are_not_in_the_list(self):
        service = re.compile(
            r'Telegram (?:Premium|Stars?|Business|Passport|Ads?|Support|account|cloud|servers|FAQ|API|Terms|Desktop)\b'
            r'|(?:joined|join|[Ii]nvite to|[Ss]hare|Everyone on|contacts on) Telegram'
            r'|Telegram Password')
        for key, text in ENGLISH.items():
            if service.search(text):
                self.assertNotIn(key, KEYS)
                self.assertEqual(shown(text, key), text)

    def test_other_languages(self):
        key = 'EnterPasscode.TouchId'
        for text, expected in [
            ('Разблокировать Telegram', 'Разблокировать TGHub'),
            ('ОБНОВИТЬ TELEGRAM', 'ОБНОВИТЬ TGHub'),
            ('вашей версией Telegram. Обновите:\nhttps://telegram.org/update', 'вашей версией TGHub. Обновите:\nhttps://telegram.org/update'),
            ('Обновите «Telegram»', 'Обновите «TGHub»'),
            ('настройках Телеграма, в Телеграме', 'настройках TGHub, в TGHub'),
            ('Телеграмма', 'Телеграмма'),
            ("Telegram'ın kilidini aç", "TGHub'ın kilidini aç"),
            ('Telegram-App', 'TGHub-App'),
            ('**Telegram**', '**TGHub**'),
            ('افتح تيليجرام (Telegram)', 'افتح TGHub'),
            ('قفل تلگرام', 'قفل TGHub'),
            ('텔레그램 잠금', 'TGHub 잠금'),
            ('@TelegramTips, t.me/Telegram, Telegram.org, TelegramTips', '@TelegramTips, t.me/Telegram, Telegram.org, TelegramTips'),
        ]:
            self.assertEqual(shown(text, key), expected)
        self.assertEqual(shown('Разблокировать Telegram', 'Settings.Premium'), 'Разблокировать Telegram')

    def test_only_the_last_name(self):
        key = 'Notifications.PermissionsSuppressWarningText'
        self.assertEqual(shown('сообщения в Telegram, настройки Telegram', key), 'сообщения в Telegram, настройки TGHub')
        # Which of the two this is cannot be told.
        self.assertEqual(shown('сообщения в Telegram', key), 'сообщения в Telegram')

    def test_the_questions_of_the_system(self):
        files = glob.glob(os.path.join(ROOT, 'Telegram', 'Telegram-iOS', '*.lproj', 'InfoPlist.strings'))
        self.assertTrue(files)
        for path in files:
            for item in generator.parse_strings(path):
                names = PATTERN.findall(item['value'])
                # The contacts go to Telegram's servers.
                self.assertEqual(len(names), 1 if item['key'] == 'NSContactsUsageDescription' else 0, path)

    def test_what_is_generated(self):
        with tempfile.TemporaryDirectory() as directory:
            header, source, data = [os.path.join(directory, name) for name in ('s.h', 's.m', 's.data')]
            generator.generate(header, source, data, generator.parse_entries(generator.parse_strings(SOURCE)), KEYS)
            with open(source, encoding='utf-8') as file:
                text = file.read()
        for key, last in KEYS.items():
            self.assertIn('@"{}": @{},'.format(key, 'YES' if last else 'NO'), text)
        literal = re.search(r'regularExpressionWithPattern:@"((?:[^"\\]|\\.)*Telegram(?:[^"\\]|\\.)*)"', text).group(1)
        self.assertEqual(literal.replace('\\\\', '\\'), generator.TGHUB_ORIGINAL_NAME_PATTERN)


if __name__ == '__main__':
    unittest.main()
