import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'database_helper.dart';

class BackupFileInfo {
  final String path;
  final String fileName;
  final DateTime modifiedAt;
  final int sizeInBytes;

  const BackupFileInfo({
    required this.path,
    required this.fileName,
    required this.modifiedAt,
    required this.sizeInBytes,
  });
}

class BackupService {
  BackupService(this.helper, this.documents);

  final DatabaseHelper helper;
  final Future<Directory> Function() documents;
  static final BackupService instance =
      BackupService(DatabaseHelper.instance, getApplicationDocumentsDirectory);

  static const String _databaseArchivePath = 'banco/afin.db';
  static const String _manifestArchivePath = 'manifest.json';
  static const String _attachmentsFolderName = 'anexos';
  static const String _backupsFolderName = 'backups';
  static const String _restoredAttachmentsFolderName = 'anexos_restaurados';

  bool _busy = false;
  Future<T> _exclusive<T>(Future<T> Function() action) async {
    if (_busy) throw StateError('Backup em andamento.');
    _busy = true;
    try {
      return await action();
    } finally {
      _busy = false;
    }
  }

  Future<bool> isManagedAttachment(File file) async {
    if (!await file.exists()) return false;
    final root = Directory(await (await documents()).resolveSymbolicLinks());
    final path = await file.resolveSymbolicLinks();
    return [_attachmentsFolderName, _restoredAttachmentsFolderName].any(
      (folder) => p.isWithin(p.join(root.path, folder), path),
    );
  }

  Future<String> createBackup() => _exclusive(() async {
        final timestamp = DateTime.now();
        final stamp = timestamp.microsecondsSinceEpoch;
        final backupsDir = await _ensureBackupsDirectory();
        final stagingDir = await backupsDir.createTemp('snapshot_');
        try {
          final stagingDatabaseDir =
              Directory(p.join(stagingDir.path, 'banco'));
          final stagingAttachmentsDir = Directory(
            p.join(stagingDir.path, _attachmentsFolderName),
          );
          await stagingDatabaseDir.create(recursive: true);
          await stagingAttachmentsDir.create(recursive: true);

          final stagedDatabaseFile =
              File(p.join(stagingDatabaseDir.path, DatabaseHelper.dbName));
          final db = await helper.database;
          final attachments = await db.transaction((txn) async {
            if ((await txn.rawQuery('PRAGMA journal_mode'))
                    .single
                    .values
                    .first ==
                'wal') {
              throw StateError('Banco em modo WAL.');
            }
            await File(db.path).copy(stagedDatabaseFile.path);
            return _collectAttachmentRecords(txn);
          });
          final manifest = <String, dynamic>{
            'created_at': timestamp.toIso8601String(),
            'database_path': _databaseArchivePath,
            'attachments': <Map<String, dynamic>>[],
          };

          for (final attachment in attachments) {
            final sourceFile = File(attachment.originalPath);
            if (!await isManagedAttachment(sourceFile)) {
              throw StateError('Anexo ausente ou invalido.');
            }

            final sanitizedName = _buildAttachmentArchiveName(
              attachment.contaId,
              sourceFile.path,
            );
            final copiedFile =
                File(p.join(stagingAttachmentsDir.path, sanitizedName));
            await copiedFile.writeAsBytes(await sourceFile.readAsBytes(),
                flush: true);

            (manifest['attachments'] as List<Map<String, dynamic>>).add({
              'financeiro_id': attachment.contaId,
              'archive_path': '$_attachmentsFolderName/$sanitizedName',
            });
          }

          final manifestFile =
              File(p.join(stagingDir.path, _manifestArchivePath));
          await manifestFile.writeAsString(jsonEncode(manifest), flush: true);

          final zipPath = p.join(backupsDir.path, 'afin_backup_$stamp.zip');
          final archive = Archive();

          archive.addFile(
            ArchiveFile(
              _databaseArchivePath,
              await stagedDatabaseFile.length(),
              await stagedDatabaseFile.readAsBytes(),
            ),
          );

          archive.addFile(
            ArchiveFile(
              _manifestArchivePath,
              await manifestFile.length(),
              utf8.encode(await manifestFile.readAsString()),
            ),
          );

          final copiedAttachments = stagingAttachmentsDir.list().where(
                (entity) => entity is File,
              );

          await for (final entity in copiedAttachments) {
            final file = entity as File;
            archive.addFile(
              ArchiveFile(
                '$_attachmentsFolderName/${p.basename(file.path)}',
                await file.length(),
                await file.readAsBytes(),
              ),
            );
          }

          final encodedZip = ZipEncoder().encode(archive);
          if (encodedZip == null) {
            throw Exception('Nao foi possivel compactar o backup.');
          }

          final zipFile = File(p.join(stagingDir.path, 'backup.tmp'));
          await zipFile.writeAsBytes(encodedZip, flush: true);
          return (await zipFile.rename(zipPath)).path;
        } finally {
          await stagingDir.delete(recursive: true);
        }
      });

  Future<List<BackupFileInfo>> listBackups() async {
    final backupsDir = await _ensureBackupsDirectory();
    final files = <BackupFileInfo>[];

    await for (final entity in backupsDir.list()) {
      if (entity is! File || p.extension(entity.path).toLowerCase() != '.zip') {
        continue;
      }

      final stat = await entity.stat();
      files.add(
        BackupFileInfo(
          path: entity.path,
          fileName: p.basename(entity.path),
          modifiedAt: stat.modified,
          sizeInBytes: stat.size,
        ),
      );
    }

    files.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
    return files;
  }

  Future<void> restoreBackup(String zipPath) => _exclusive(() async {
        final dir = await _ensureBackupsDirectory();
        final zip = File(zipPath);
        if (p.dirname(await zip.resolveSymbolicLinks()) != dir.path ||
            p.extension(zipPath) != '.zip') {
          throw const FormatException('Backup fora da pasta local.');
        }
        final archive =
            ZipDecoder().decodeBytes(await zip.readAsBytes(), verify: true);
        if (archive.files.map((entry) => entry.name).toSet().length !=
            archive.length) {
          throw const FormatException('Entradas duplicadas.');
        }
        final manifest = _readManifest(archive);
        final dbEntry = archive.findFile(_databaseArchivePath);
        if (dbEntry == null) throw const FormatException('Banco ausente.');
        final work = await dir.createTemp('restore_');
        final target = await Directory(
                p.join(dir.parent.path, _restoredAttachmentsFolderName))
            .create(recursive: true);
        final photos = await target.createTemp('batch_');
        var committed = false;
        try {
          final snapshot = File(p.join(work.path, 'snapshot.db'));
          await snapshot.writeAsBytes(dbEntry.content as List<int>,
              flush: true);
          final source = await openDatabase(snapshot.path,
              readOnly: true, singleInstance: false);
          try {
            if (await source.getVersion() != DatabaseHelper.dbVersion ||
                (await source.rawQuery('PRAGMA integrity_check'))
                        .single
                        .values
                        .first !=
                    'ok' ||
                (await source.rawQuery('PRAGMA foreign_key_check'))
                    .isNotEmpty) {
              throw const FormatException(
                  'Banco corrompido ou versao incompatível.');
            }
            final paths = <int, String>{};
            for (final item in manifest) {
              final id = item['financeiro_id'] as int;
              final name = item['archive_path'] as String;
              if (paths.containsKey(id) ||
                  !RegExp(r'^anexos/financeiro_\d+_[\w.-]+$').hasMatch(name)) {
                throw const FormatException('Manifesto inválido.');
              }
              final entry = archive.findFile(name);
              if (entry == null) throw const FormatException('Anexo ausente.');
              final file =
                  File(p.join(photos.path, id.toString() + p.extension(name)));
              await file.writeAsBytes(entry.content as List<int>, flush: true);
              paths[id] = file.path;
            }
            final db = await helper.database;
            const tables = [
              'clientes',
              'telefones',
              'grupos_financeiros',
              'financeiro'
            ];
            await db.transaction((txn) async {
              for (final table in tables.reversed) {
                await txn.delete(table);
              }
              for (final table in tables) {
                final columns =
                    (await txn.rawQuery('PRAGMA table_info($table)'))
                        .map((row) => row['name'] as String)
                        .toList();
                for (final row in await source.query(table, columns: columns)) {
                  final values = Map<String, Object?>.of(row);
                  if (table == 'financeiro') {
                    final path = paths.remove(row['id']);
                    if ((row['foto_path'] as String? ?? '').trim().isNotEmpty &&
                        path == null) {
                      throw const FormatException('Backup incompleto.');
                    }
                    values['foto_path'] = path;
                    DateTime.parse(row['data_vencimento'] as String);
                    DateTime.parse(row['data_emissao'] as String);
                    final amount = row['valor'] as num;
                    if (!amount.isFinite || amount <= 0) {
                      throw const FormatException('Valor invalido.');
                    }
                    if (row['data_pagamento'] != null) {
                      DateTime.parse(row['data_pagamento'] as String);
                    }
                  }
                  await txn.insert(table, values);
                }
              }
              if (paths.isNotEmpty) {
                throw const FormatException('Anexo sem conta.');
              }
            });
            committed = true;
          } finally {
            await source.close();
          }
        } finally {
          if (!committed) await photos.delete(recursive: true);
          await work.delete(recursive: true);
        }
      });

  Future<Directory> _ensureBackupsDirectory() async {
    final root = Directory(await (await documents()).resolveSymbolicLinks());
    final directory = Directory(p.join(root.path, _backupsFolderName));
    await directory.create(recursive: true);
    return directory;
  }

  Future<List<_AttachmentRecord>> _collectAttachmentRecords(
      DatabaseExecutor db) async {
    final rows = await db.query(
      'financeiro',
      columns: ['id', 'foto_path'],
      where: 'foto_path IS NOT NULL AND TRIM(foto_path) <> ?',
      whereArgs: [''],
    );

    return rows
        .map(
          (row) => _AttachmentRecord(
            contaId: row['id'] as int,
            originalPath: row['foto_path'] as String,
          ),
        )
        .toList();
  }

  List<Map<String, dynamic>> _readManifest(Archive archive) {
    final manifestEntry = archive.findFile(_manifestArchivePath);
    if (manifestEntry == null) {
      throw const FormatException('Manifesto ausente ou invalido.');
    }

    final decoded = jsonDecode(
      utf8.decode(manifestEntry.content as List<int>),
    ) as Map<String, dynamic>;

    if (decoded['database_path'] != _databaseArchivePath) {
      throw const FormatException('Banco incorreto.');
    }
    final attachments = decoded['attachments'];
    if (attachments is! List) {
      throw const FormatException('Manifesto ausente ou invalido.');
    }

    return attachments
        .cast<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  String _buildAttachmentArchiveName(int contaId, String originalPath) {
    final extension = p.extension(originalPath);
    final baseName = p.basenameWithoutExtension(originalPath);
    final safeName = baseName.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return 'financeiro_${contaId}_$safeName$extension';
  }
}

class _AttachmentRecord {
  final int contaId;
  final String originalPath;

  const _AttachmentRecord({
    required this.contaId,
    required this.originalPath,
  });
}
