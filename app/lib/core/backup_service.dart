import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/app_database.dart';
import 'api_client.dart';
import 'error_reporter.dart';

class BackupInfo {
  const BackupInfo({
    required this.id,
    required this.filename,
    required this.sizeBytes,
    required this.sizeFormatted,
    this.checksum,
    this.deviceName,
    this.notes,
    required this.createdAt,
  });

  final String id;
  final String filename;
  final int sizeBytes;
  final String sizeFormatted;
  final String? checksum;
  final String? deviceName;
  final String? notes;
  final DateTime createdAt;

  factory BackupInfo.fromMap(Map<String, dynamic> map) {
    DateTime parsedDate;
    try {
      parsedDate = DateTime.parse(map['createdAt']?.toString() ?? '');
    } catch (_) {
      parsedDate = DateTime.now();
    }
    return BackupInfo(
      id: map['id']?.toString() ?? map['filename']?.toString() ?? '',
      filename: map['filename']?.toString() ?? 'backup.enc',
      sizeBytes: (map['sizeBytes'] as num?)?.toInt() ?? 0,
      sizeFormatted: map['sizeFormatted']?.toString() ??
          '${(((map['sizeBytes'] ?? 0) as num) / 1024).toStringAsFixed(1)} KB',
      checksum: map['checksum']?.toString(),
      deviceName: map['deviceName']?.toString(),
      notes: map['notes']?.toString(),
      createdAt: parsedDate,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'filename': filename,
        'sizeBytes': sizeBytes,
        'sizeFormatted': sizeFormatted,
        'checksum': checksum,
        'deviceName': deviceName,
        'notes': notes,
        'createdAt': createdAt.toIso8601String(),
      };
}

class BackupService {
  BackupService({ApiClient? apiClient}) : _apiClient = apiClient ?? ApiClient();

  final ApiClient _apiClient;
  static const String _kLastBackupKey = 'backup.last_cloud_backup_time';

  /// Obtains the raw local SQLite file
  Future<File> getLocalDatabaseFile() async {
    return await AppDatabase.instance.databaseFile();
  }

  /// Creates a clean point-in-time snapshot file of the SQLite database
  Future<File> createLocalSnapshot({String? customPrefix}) async {
    final dbFile = await getLocalDatabaseFile();
    if (!await dbFile.exists()) {
      throw Exception('DATABASE_NOT_FOUND: No local database exists to back up.');
    }

    // Recent changes can still be in the "-wal" journal file; fold them into
    // the main file first so the copy holds every bill.
    try {
      final db = await AppDatabase.instance.database;
      await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (e) { ErrorReporter.report(e, where: 'Backup: flush database'); }

    final tempDir = await getTemporaryDirectory();
    final timestamp = DateTime.now().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final prefix = customPrefix ?? 'billket_vault';
    final snapshotPath = '${tempDir.path}/${prefix}_$timestamp.enc';

    final snapshotFile = await dbFile.copy(snapshotPath);
    return snapshotFile;
  }

  /// Uploads a local snapshot to Billket Cloud (AWS S3 vault)
  Future<BackupInfo> uploadToCloud({
    File? snapshotFile,
    String? notes,
    String? deviceName,
    ApiClient? clientOverride,
  }) async {
    final client = clientOverride ?? _apiClient;
    final file = snapshotFile ?? await createLocalSnapshot();
    final bytes = await file.readAsBytes();
    final base64String = base64Encode(bytes);

    final defaultDeviceName = kIsWeb
        ? 'Web Browser'
        : Platform.isAndroid
            ? 'Android Device'
            : Platform.isIOS
                ? 'iPhone / iPad'
                : Platform.isWindows
                    ? 'Windows Workstation'
                    : 'Billing Device';

    final filename = file.path.split(Platform.pathSeparator).last;

    // A dropped connection is retried twice (2 s, then 4 s). A plan or
    // permission refusal is not retried. The worst case is one extra copy.
    late Map<String, dynamic> res;
    for (var attempt = 0;; attempt++) {
      try {
        res = await client.uploadBackup(
          base64Data: base64String,
          filename: filename,
          deviceName: deviceName ?? defaultDeviceName,
          notes: notes,
        );
        break;
      } catch (e) {
        final msg = e.toString();
        final refused = msg.contains('402') || msg.contains('403') || msg.contains('PLAN_REQUIRED') || msg.contains(' plan') ||
            msg.contains('400') || msg.contains('413');
        if (refused || attempt >= 2) rethrow;
        await Future<void>.delayed(Duration(seconds: 2 << attempt));
      }
    }

    final backupData = res['backup'] as Map<String, dynamic>? ?? {};
    final info = BackupInfo.fromMap(backupData);

    // Save timestamp in local prefs
    await setLastCloudBackupTime(info.createdAt);

    return info;
  }

  /// Fetches the list of all cloud backup snapshots for the active business
  Future<List<BackupInfo>> listCloudBackups({ApiClient? clientOverride}) async {
    final client = clientOverride ?? _apiClient;
    final list = await client.fetchBackups();
    return list.map((m) => BackupInfo.fromMap(m)).toList();
  }

  /// Downloads a cloud snapshot and atomically replaces the local SQLite database
  Future<void> restoreFromCloud({
    required String backupId,
    ApiClient? clientOverride,
  }) async {
    final client = clientOverride ?? _apiClient;
    final data = await client.downloadBackup(backupId);
    final base64String = data['base64Data']?.toString();
    if (base64String == null || base64String.isEmpty) {
      throw Exception('RESTORE_FAILED: Backup snapshot is empty or corrupt.');
    }

    final rawBytes = base64Decode(base64String);
    // Never replace the data on this phone with something that is not a
    // database (a damaged or partial download).
    const header = 'SQLite format 3';
    if (rawBytes.length < 100 || String.fromCharCodes(rawBytes.take(header.length)) != header) {
      throw Exception('RESTORE_FAILED: The backup file is damaged, so nothing was changed on this phone.');
    }

    // Fold recent changes into the main file, then close the database.
    try {
      final db = await AppDatabase.instance.database;
      await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (e) { ErrorReporter.report(e, where: 'Restore: flush database'); }
    await AppDatabase.instance.closeConnection();

    final targetDbFile = await getLocalDatabaseFile();
    // A permanent copy of everything on this phone before the restore (kept in
    // the app's own storage, never overwritten or deleted), so data made after
    // the backup can always be recovered.
    final docs = await getApplicationDocumentsDirectory();
    final safetyDir = Directory('${docs.path}/pre_restore');
    await safetyDir.create(recursive: true);
    final stamp = DateTime.now().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    if (await targetDbFile.exists()) {
      await targetDbFile.copy('${safetyDir.path}/before_restore_$stamp.db');
    }
    // Old journal files belong to the old database; moved aside (not deleted)
    // so they can never be applied on top of the restored one.
    for (final suffix in ['-wal', '-shm', '-journal']) {
      final f = File('${targetDbFile.path}$suffix');
      if (await f.exists()) {
        await f.rename('${safetyDir.path}/before_restore_$stamp.db$suffix');
      }
    }

    // Write to a new file first, then swap it in, so a crash mid-way never
    // leaves a half-written database.
    final incoming = File('${targetDbFile.path}.restoring');
    await incoming.writeAsBytes(rawBytes, flush: true);
    await incoming.rename(targetDbFile.path);

    // Re-initialize database
    await AppDatabase.instance.database;
  }

  /// Shares the encrypted backup file via WhatsApp, Drive, Email, or Filesystem
  Future<void> exportLocalBackup({String? subject}) async {
    final snapshot = await createLocalSnapshot(customPrefix: 'billket_export');
    await Share.shareXFiles(
      [XFile(snapshot.path)],
      subject: subject ?? 'Billket Business Backup Snapshot',
      text: 'Encrypted Billket Database Snapshot - Keep safe for disaster recovery.',
    );
  }

  /// Deletes a cloud backup
  Future<void> deleteCloudBackup(String backupId, {ApiClient? clientOverride}) async {
    final client = clientOverride ?? _apiClient;
    await client.deleteBackup(backupId);
  }

  /// Gets the last cloud backup time from SharedPreferences
  Future<DateTime?> getLastCloudBackupTime() async {
    final prefs = await SharedPreferences.getInstance();
    final iso = prefs.getString(_kLastBackupKey);
    if (iso != null && iso.isNotEmpty) {
      return DateTime.tryParse(iso);
    }
    return null;
  }

  /// Sets the last cloud backup time
  Future<void> setLastCloudBackupTime(DateTime dt) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLastBackupKey, dt.toIso8601String());
  }
}
