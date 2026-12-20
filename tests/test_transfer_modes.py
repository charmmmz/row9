import inspect
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import Mock, patch

from app.downloader.downloader import Downloader
from app.filetransfer import FileTransfer
from app.sync import FileMonitorHandler, Sync
from app.utils.types import DownloaderType, RmtMode, SyncType
from web.action import WebAction
from web.backend.studio import CONFIG
from web.backend.studio_records import schema


class TransferModesTest(unittest.TestCase):
    def test_minimum_transfer_size_applies_before_identification(self):
        transfer = object.__new__(FileTransfer)
        transfer.progress = Mock()
        transfer.media = Mock()
        transfer.media.get_media_info_on_files.return_value = None
        transfer.dbhelper = Mock()
        transfer.dbhelper.is_transfer_notin_blacklist.return_value = True
        transfer._min_filesize = 150 * 1024 * 1024

        with TemporaryDirectory() as root:
            short = str(Path(root) / 'Trailer.mkv')
            feature = str(Path(root) / 'Movie.mkv')
            with open(short, 'wb') as handle:
                handle.truncate(61 * 1024 * 1024)
            with open(feature, 'wb') as handle:
                handle.truncate(150 * 1024 * 1024)

            for input_path, options in ((root, {'files': [short, feature]}), (root, {})):
                with self.subTest(options=options):
                    transfer.media.reset_mock()
                    transfer.transfer_media(SyncType.MON, input_path, rmt_mode=RmtMode.LINK, **options)
                    self.assertEqual(transfer.media.get_media_info_on_files.call_args.args[0], [feature])

            transfer.media.reset_mock()
            skipped, _ = transfer.transfer_media(SyncType.MON, short, rmt_mode=RmtMode.LINK)
            self.assertTrue(skipped)
            transfer.media.get_media_info_on_files.assert_not_called()

            transfer.transfer_media(SyncType.MAN, short, rmt_mode=RmtMode.LINK, min_filesize=0)
            self.assertEqual(transfer.media.get_media_info_on_files.call_args.args[0], [short])

    def test_watch_retries_a_growing_download_at_the_minimum_size(self):
        sync = object.__new__(inspect.getclosurevars(Sync).nonlocals['cls'])
        sync._synced_files = []
        sync._need_sync_paths = {}
        sync._waiting_for_size = set()
        sync.filetransfer = Mock()
        sync.filetransfer.transfer_media.return_value = (True, "")
        sync.filetransfer.check_ignore.side_effect = lambda paths: (paths, '')
        sync.filetransfer.is_target_dir_path.return_value = False
        sync.filetransfer.is_below_minimum_size.side_effect = lambda path: Path(path).stat().st_size < 8

        with TemporaryDirectory() as root:
            sync.sync_dir_config = {root: {'target': root + '-library', 'unknown': root + '-unknown',
                                           'onlylink': False, 'syncmod': RmtMode.LINK}}
            path = Path(root) / 'Movie.mkv'
            path.write_bytes(b'small')
            event = SimpleNamespace(is_directory=False, src_path=str(path))
            handler = FileMonitorHandler(root, sync)
            handler.on_created(event)
            handler.on_modified(event)
            sync.filetransfer.transfer_media.assert_not_called()

            path.write_bytes(b'big file')
            handler.on_modified(event)
            handler.on_modified(event)
            sync.filetransfer.transfer_media.assert_called_once()
            self.assertNotIn(str(path), sync._waiting_for_size)

    def test_removed_modes_are_absent_from_settings(self):
        local_modes = {'copy', 'link', 'softlink', 'move'}
        defaults = next(f for _, _, fields in CONFIG['library'] for f in fields if f['key'] == 'pt.rmt_mode')
        sync = next(f for f in schema(None, 'directorysync', '') if f['key'] == 'MODE')
        self.assertEqual(set(defaults['options']), local_modes)
        self.assertEqual(set(sync['options']), local_modes | {'rclone', 'rclonecopy'})

    def test_removed_default_mode_stops_transfer_before_looking_up_files(self):
        transfer = object.__new__(FileTransfer)
        transfer.progress = Mock()
        config = Mock()
        config.get_config.side_effect = lambda key: {'rmt_mode': 'miniocopy'} if key == 'pt' else {}

        with patch('app.filetransfer.Config', return_value=config):
            transfer.init_config()
        success, message = transfer.transfer_media(SyncType.MAN, '/missing/title.mkv')

        self.assertFalse(success)
        self.assertIn('基础设置', message)

    def test_download_transfer_skips_torrents_when_mode_is_unavailable(self):
        downloader = object.__new__(inspect.getclosurevars(Downloader).nonlocals['cls'])
        client = Mock()
        client.get_transfer_task.return_value = []
        downloader._default_client_type = DownloaderType.QB
        downloader.clients = {DownloaderType.QB.value: client}
        downloader._pt_rmt_mode = None

        downloader.transfer()

        client.get_transfer_task.assert_not_called()
        client.set_torrents_status.assert_not_called()
        client.delete_torrents.assert_not_called()

    def test_download_transfer_is_limited_to_configured_monitor_directories(self):
        downloader = object.__new__(inspect.getclosurevars(Downloader).nonlocals['cls'])
        client = Mock()
        movie_paths = [f'/media-0{index}/video/Movie/example.mkv' for index in (1, 2, 3)]
        client.get_transfer_task.return_value = [
            *[{'id': path, 'path': path} for path in movie_paths],
            {'id': 'other-disk', 'path': '/media-04/video/Movie/example.mkv'},
            {'id': 'similar-prefix', 'path': '/media-01/video-backup/example.mkv'},
        ]
        downloader._default_client_type = DownloaderType.QB
        downloader.clients = {DownloaderType.QB.value: client}
        downloader._pt_rmt_mode = RmtMode.LINK
        downloader.filetransfer = Mock()
        downloader.filetransfer.transfer_media.return_value = (True, '')

        with patch('app.downloader.downloader.Config') as config:
            config.return_value.get_config.return_value = {
                'pt_monitor_paths': ['/media-01/video', '/media-02/video', '/media-03/video'],
            }
            downloader.transfer()

        self.assertEqual([call.kwargs['in_path'] for call in downloader.filetransfer.transfer_media.call_args_list], movie_paths)
        self.assertEqual([call.kwargs['rmt_mode'] for call in downloader.filetransfer.transfer_media.call_args_list], [RmtMode.LINK] * 3)
        self.assertEqual([call.kwargs['ids'] for call in client.set_torrents_status.call_args_list], movie_paths)
        client.delete_torrents.assert_not_called()

    def test_sync_skips_removed_rule_and_keeps_supported_rule(self):
        sync = object.__new__(inspect.getclosurevars(Sync).nonlocals['cls'])
        with TemporaryDirectory() as root:
            legacy_dest = Path(root) / 'legacy-dest'
            sync._sync_paths = [
                SimpleNamespace(ID=1, SOURCE=root, DEST=str(legacy_dest), UNKNOWN=None,
                                MODE='minio', ENABLED=1, RENAME=0),
                SimpleNamespace(ID=2, SOURCE=root, DEST=None, UNKNOWN=None,
                                MODE='link', ENABLED=1, RENAME=1),
            ]
            sync.init_sync_dirs()

            self.assertFalse(legacy_dest.exists())
            self.assertEqual(sync.sync_dir_config[root]['syncmod'], RmtMode.LINK)

        action = object.__new__(WebAction)
        action.dbhelper = Mock()
        action.dbhelper.get_config_sync_paths.return_value = sync._sync_paths
        paths = action.get_directorysync()['result']
        self.assertEqual(paths[0]['syncmod_name'], '请重新选择转移方式')
        self.assertEqual(paths[1]['syncmod_name'], RmtMode.LINK.value)

    def test_removed_history_mode_cannot_fall_back_during_retry(self):
        action = object.__new__(WebAction)
        action.dbhelper = Mock()
        legacy = SimpleNamespace(SOURCE_PATH='/source', SOURCE_FILENAME='old.mkv',
                                 DEST='/bucket/movies', MODE='Minio复制')
        supported = SimpleNamespace(SOURCE_PATH='/source', SOURCE_FILENAME='new.mkv',
                                    DEST='/library', MODE=RmtMode.LINK.value)
        action.dbhelper.get_transfer_path_by_id.side_effect = [[legacy], [supported]]

        with patch('web.action.FileTransfer') as filetransfer:
            filetransfer.return_value.transfer_media.return_value = (True, '')
            result = action.re_identification({'flag': 'history', 'ids': [1, 2]})

        self.assertNotEqual(result['retcode'], 0)
        self.assertIn('手动选择', result['retmsg'])
        filetransfer.return_value.transfer_media.assert_called_once_with(
            in_from=SyncType.MAN, rmt_mode=RmtMode.LINK, in_path='/source/new.mkv', target_dir='/library')

    def test_web_rejects_removed_modes_before_changing_settings_or_starting_transfer(self):
        action = object.__new__(WebAction)
        action.dbhelper = Mock()
        with patch('web.action.Config') as config, patch('web.action.FileTransfer') as transfer:
            self.assertNotEqual(action._WebAction__update_config({'pt.rmt_mode': 'minio'})['code'], 0)
            self.assertNotEqual(action._WebAction__add_or_edit_sync_path({'syncmod': 'minio'})['code'], 0)
            self.assertNotEqual(action._WebAction__rename({'syncmod': 'minio'})['retcode'], 0)
            self.assertNotEqual(action._WebAction__rename_udf({'syncmod': 'miniocopy'})['retcode'], 0)
        config.assert_not_called()
        transfer.assert_not_called()
        self.assertEqual(action.dbhelper.mock_calls, [])
