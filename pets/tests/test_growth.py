from datetime import datetime, timezone
from pathlib import Path
import tempfile
import unittest
from token_pet.ledger import Ledger, DEFAULT_THRESHOLDS

NOW = datetime(2026, 10, 6, 10, tzinfo=timezone.utc)

class GrowthTests(unittest.TestCase):
    def test_all_level_and_evolution_boundaries(self):
        with tempfile.TemporaryDirectory() as directory:
            ledger = Ledger(Path(directory) / 'pet.sqlite')
            ledger.adopt(0)
            for index, threshold in enumerate(DEFAULT_THRESHOLDS):
                for total, expected in [(threshold, index + 1), (threshold + 1, index + 1)] + ([(threshold - 1, index)] if threshold else []):
                    with ledger.db:
                        ledger.db.execute('DELETE FROM meals')
                        ledger.db.execute("INSERT INTO meals VALUES('boundary','2026-10-06','test-model',?)", (total,))
                    state = ledger.snapshot(NOW)
                    self.assertEqual(state['level'], expected)
                    self.assertEqual((state['level'] - 1) // 4, 0 if total < 1_000_000_000 else 1 if total < 10_000_000_000 else 2)
                    self.assertEqual(state['level'] == 12, total >= 100_000_000_000)
                    self.assertGreaterEqual(state['progress'], 0)
                    self.assertLessEqual(state['progress'], 100)
            ledger.close()

    def test_old_save_rebalances_once_without_resetting_intake_or_baselines(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'pet.sqlite'
            ledger = Ledger(path)
            ledger.adopt(1)
            ledger.configure(source='account', transport='ble')
            with ledger.db:
                ledger.db.execute("INSERT INTO meals VALUES('old','2026-10-06','test-model',650000000)")
                ledger.db.execute("DELETE FROM meta WHERE key='growth_rules_version'")
                ledger.set('thresholds', list(range(12)))
                ledger.set('highest_level', 12)
                ledger.set('account_total', 1234567890)
                ledger.set('account_rebaseline', False)
                ledger.set('display_date', '2026-10-06')
                ledger.db.execute("INSERT INTO files VALUES('cursor','inode',42,700,'test-model')")
            epoch, seq = ledger.get('epoch'), ledger.get('seq')
            ledger.close()
            ledger = Ledger(path)
            state = ledger.snapshot(NOW)
            self.assertEqual(state['epoch'], epoch)
            self.assertEqual(state['seq'], seq + 1)
            self.assertEqual(state['level'], 3)
            self.assertEqual(state['pet_tokens_total'], 650_000_000)
            self.assertEqual(state['family'], 1)
            self.assertTrue(state['adopted'])
            self.assertEqual(state['source'], 'account')
            self.assertEqual(state['transport'], 'ble')
            self.assertEqual(ledger.get('account_total'), 1234567890)
            self.assertFalse(ledger.get('account_rebaseline'))
            self.assertEqual(ledger.db.execute("SELECT offset FROM files WHERE key='cursor'").fetchone()[0], 42)
            ledger.close()
            ledger = Ledger(path)
            self.assertEqual(ledger.snapshot(NOW)['seq'], seq + 1)
            ledger.close()
