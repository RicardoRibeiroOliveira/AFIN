import 'dart:io';
import 'package:archive/archive.dart';
import 'package:sqflite/sqflite.dart';
import 'package:afin/services/backup_service.dart';
import 'package:afin/services/database_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Restaura a copia local e preserva dados se o ZIP falhar',
      (tester) async {
    final root = await (await getTemporaryDirectory()).createTemp('afin_test_');
    final helper = DatabaseHelper(directory: root.path);
    final service = BackupService(helper, () async => root);
    try {
      final db = await helper.database;
      await db.insert(
          'clientes', {'nome': 'QA', 'documento': '001', 'tipo_pessoa': 'CPF'});
      final folder = await Directory('${root.path}/anexos').create();
      final file = await File('${folder.path}/foto.jpg').writeAsString('teste');
      await db.insert('financeiro', {
        'cliente_id': 1,
        'tipo': 'Pagar',
        'valor': 15.25,
        'status': 'Pendente',
        'data_vencimento': '2026-12-25',
        'foto_path': file.path
      });
      await expectLater(
          helper.deleteCliente(1), throwsA(isA<DatabaseException>()));
      await helper.marcarContaComoPagaOuRecebida(
          contaId: 1, valorRecebido: 14.75, dataPagamento: DateTime.now());
      expect((await helper.getResumoMensal())['totalPago'], 14.75);
      await helper.estornarConta(1);
      expect((await helper.getResumoMensal())['totalPago'], 0);
      final zip = await service.createBackup();
      await file.delete();
      await expectLater(service.createBackup(), throwsStateError);
      expect(await service.listBackups(), hasLength(1));
      await db.delete('financeiro');
      await db.delete('clientes');
      await service.restoreBackup(zip);
      final row = (await db.query('financeiro')).single;
      expect(row['valor'], 15.25);
      expect(await File(row['foto_path'] as String).readAsString(), 'teste');
      await db.update('clientes', {'nome': 'Atual'});
      final incomplete = Archive();
      for (final entry
          in ZipDecoder().decodeBytes(await File(zip).readAsBytes())) {
        if (!entry.name.startsWith('anexos/')) incomplete.addFile(entry);
      }
      await File(zip).writeAsBytes(ZipEncoder().encode(incomplete)!);
      await expectLater(service.restoreBackup(zip), throwsFormatException);
      expect((await db.query('clientes')).single['nome'], 'Atual');
      await File(zip).writeAsString('invalido');
      await expectLater(service.restoreBackup(zip), throwsA(anything));
      expect((await db.query('clientes')).single['nome'], 'Atual');
    } finally {
      await helper.closeDatabase();
      await root.delete(recursive: true);
    }
  });
}
