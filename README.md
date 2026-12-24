# AFIN

Aplicativo Android para controlar contas a pagar e a receber no aparelho. Funciona offline, sem servidor, autenticação ou sincronização com Google Drive. O clone contém o projeto Android. Outras plataformas não foram configuradas.

## Contexto acadêmico

O AFIN é um projeto de curricularização da extensão desenvolvido na disciplina de Banco de Dados da Fatec Itapetininga. O protótipo aplica conceitos de modelagem relacional ao controle financeiro de clientes, contas a pagar e contas a receber.

O cadastro de clientes e telefones demonstra o relacionamento de um para muitos. A restrição de exclusão de clientes com contas vinculadas exemplifica a integridade referencial. O painel usa consultas de agregação para comparar valores previstos e realizados, e a restauração de backups usa transações para preservar os dados em caso de falha.

## Do clone à primeira execução

Use Flutter estável (referência local 3.44.6, Dart 3.12.2), Git, Android Studio com SDK Android, ferramentas de linha de comando e JDK 17. No Windows, inclua flutter/bin no PATH e habilite o modo de desenvolvedor se o Flutter solicitar suporte a links simbólicos.

Na raiz que contém pubspec.yaml, execute no PowerShell

~~~powershell
flutter doctor -v
flutter doctor --android-licenses
flutter pub get
flutter emulators
flutter emulators --launch Medium_Phone
flutter devices
flutter run -d emulator-5554
~~~

Substitua os identificadores pelos exibidos localmente. Em aparelho físico, habilite a depuração USB e autorize o computador. Com flutter run ativo, r recarrega a interface, R reinicia o app e q encerra a sessão.

O SDK fica fora do repositório. O Flutter gera .dart_tool, build, android/local.properties e o wrapper do Gradle durante a preparação e compilação. Preserve pubspec.lock. Se o dispositivo ficar offline, aguarde o Android inicializar e repita flutter devices. Se o Gradle falhar, confira os caminhos do SDK e do Java em flutter doctor -v.

## Operação e regras

1. Em Clientes, cadastre nome, CPF ou CNPJ e telefone com DDD. A validação de comprimento não verifica titularidade nem dígitos verificadores.
2. Em Contas, selecione Pagar ou Receber, cadastre o grupo e associe o cliente. Informe descrição, valor positivo e vencimento. A câmera e a galeria permitem anexar uma imagem.
3. Registre a baixa com data e valor efetivo. O estorno retorna a conta para Pendente e limpa data e valor da baixa.
4. No Dashboard, os totais previstos consideram vencimentos do mês, inclusive contas já baixadas. Os realizados usam a data da baixa. As abas mostram o mês atual e o próximo.

## Arquitetura e dados

O ponto de entrada lib/main.dart inicializa o banco e abre AfinApp. O fluxo é tela → serviço → armazenamento local. As telas mantêm estado com StatefulWidget, setState e FutureBuilder. O retorno de um cadastro dispara nova consulta.

| Caminho | Responsabilidade |
| --- | --- |
| lib/models | Entidades Dart e conversão de campos para mapas SQLite |
| lib/view | Painel, clientes, formulários, contas e grupos |
| lib/services/database_helper.dart | Abertura, migrações, índices, transações e consultas com sqflite |
| lib/services/backup_service.dart | Arquivos privados, manifesto JSON, compactação ZIP e restauração |
| android/app | Entrada Android em Kotlin, manifesto XML e build Gradle Kotlin DSL |
| pubspec.yaml | Versão, dependências e configuração do ícone |

O SQLite afin.db usa esquema v5. clientes tem documento único. telefones pertence ao cliente e é removido em cascata. financeiro impede excluir clientes com lançamentos vinculados. O grupo é armazenado pelo nome na conta. O catálogo de grupos exige nome único por tipo. Valores usam REAL e datas são texto. Considere arredondamento ao reconciliar centavos. Para alterar o esquema, incremente a versão, atualize criação e migração, revise o formato de backup e teste tanto a instalação limpa quanto a atualização com registros existentes.

## Backup e recuperação

No Dashboard, use Criar Backup Compactado. A pasta backups nos documentos privados do app recebe um ZIP com banco/afin.db, manifest.json e anexos/. Confira se a cópia aparece em Restaurar Backup Local. O ZIP fica no dispositivo e pode ser perdido junto com o aparelho ou ao desinstalar o app.

Antes de restaurar, crie uma cópia do estado atual. Selecione a cópia pela data e confirme a substituição. O serviço verifica o ZIP, o manifesto, os anexos e a integridade e versão do banco temporário. Copia as linhas em uma transação, remapeando as imagens. Se a transação falhar, o SQLite desfaz as gravações. Confira clientes, totais e anexos após a restauração.

A restauração requer o esquema atual. Uma imagem ausente impede criar uma cópia completa. Arquivos grandes consomem memória durante a compactação. Anexos antigos podem permanecer na pasta privada depois de restaurar.

## Segurança e publicação

O banco, as imagens e o ZIP contêm dados pessoais e financeiros sem criptografia própria. Quem conseguir abrir o app tem acesso aos cadastros. Use bloqueio do dispositivo e dados fictícios em testes. O manifesto solicita a desativação de backup automático e bloqueia tráfego em texto claro. O ZIP local não tem assinatura de autenticidade.

Não versione dados reais, certificados privados, senhas ou arquivos de assinatura. Se uma credencial vazar, revogue-a no provedor antes de limpar o histórico. Para distribuição, configure uma identidade de publicação e assinatura release fora do repositório. O identificador atual é com.example.projeto. Alterá-lo cria outra instalação. A configuração release deixou de usar a chave debug.

## Verificação e manutenção

~~~powershell
flutter analyze
flutter test
flutter test integration_test/backup_test.dart -d emulator-5554
flutter build apk --debug
~~~

Use um emulador descartável para integração. O teste instala um executável de teste e cria banco e arquivos temporários isolados. Execute flutter run novamente para abrir a versão normal. O APK de desenvolvimento fica em build/app/outputs/flutter-apk/app-debug.apk.

O teste de interface verifica rolagem e acesso ao backup em tela baixa. A integração cobre restrição de exclusão, pagamento, estorno, anexo ausente, restauração com foto e preservação dos dados diante de cópia incompleta ou corrompida.

Para a regressão manual, confira documento duplicado, filtros por cliente e grupo, vencimentos na virada do mês e do ano, recusa da câmera, cancelamento da restauração e persistência após reiniciar em modo avião. Antes de atualizar dependências, consulte flutter pub outdated e repita as verificações.
