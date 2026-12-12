# WorkLog

Aplicativo nativo para macOS, de uso pessoal, para controle de tempo em projetos e demandas através de um cronômetro integrado à Menu Bar / Notch. Para colegas em Windows, há também a versão desktop dedicada em [`desktop-windows/`](desktop-windows/README.md).

## Atividades no macOS 0.4.0

Em **Atividades → Configurar monitoramento**, escolha **Observador** para ver estatísticas ou **Assistente** para também receber sugestões no notch ou junto à barra de menu. Clique em **Aplicar**. A coleta vem desativada e funciona mesmo com o cronômetro parado.

Para identificar projetos, habilite **Identificar a janela em foco**, autorize a Acessibilidade e adicione vínculos em **Editar Projeto → Identificação automática**. Em **Atividades → Revisar**, confira períodos sem registro e transfira intervalos apontados no projeto errado. Toda alteração exige confirmação.

O [guia de Atividades](docs/atividades-macos.md) explica os sinais disponíveis, as regras de privacidade e a correção de tempo.

## Tecnologias

Swift, SwiftUI, SwiftData, Swift Charts, MenuBarExtra, Observation e Async/Await. A integração com o macOS usa AppKit, Accessibility, Core Graphics, Core Audio e Carbon.

## Arquitetura

MVVM + Repository Pattern + Dependency Injection, com separação completa de responsabilidades:

```
Model        → structs/@Model (SwiftData) desacoplados de UI e persistência
Repository   → única camada que fala com o ModelContext (CRUD + queries)
Service      → regras de negócio que não pertencem a um repositório específico
                (Timer, Validação, Idle, Atalhos, Exportação, Backup, Launch at Login)
ViewModel    → @Observable, MainActor, orquestra Repository/Service para a View
View         → SwiftUI puro, sem lógica de negócio
```

Toda dependência é resolvida por um único `DependencyContainer` (`Core/DI`), injetado via `Environment` do SwiftUI. Não há singletons implícitos além do `PersistenceController` (o container SwiftData em si).

## Estrutura de pastas

```
WorkLog/
  Activities/     Coleta local, regras de identificação, sugestões e painel de atividades
  App/            WorkLogApp (entry point), ContentView
  Core/
    DI/           DependencyContainer, EnvironmentKey
    Extensions/   TimeInterval/DateFormatter helpers
    Utilities/
  Models/         Project, Session, AppSettings, ShortcutBinding, KeyCombo, enums
  Persistence/     PersistenceController (ModelContainer)
  Repositories/   ProjectRepository, SessionRepository, SettingsRepository, ShortcutBindingRepository
  Services/       TimerService, IdleDetectionService, ValidationService,
                  ExportService, ShortcutsService, LaunchAtLoginService, BackupService
  ViewModels/     Um ViewModel por tela/feature
  MenuBar/        Label e Popover da Menu Bar
  Dashboard/      Janela principal com Sidebar
  Projects/       Lista, formulário e detalhe de projetos
  Timer/          Formulário de sessão manual
  Reports/        Relatórios com filtros e exportação
  Settings/       Preferências, atalhos, backup
  Components/     Views reutilizáveis (linhas de projeto/sessão, cards, botões)
WorkLogTests/     Testes unitários (Swift Testing)
WorkLogUITests/   Testes de interface (XCTest/XCUITest)
```

## Fluxo do aplicativo

1. `WorkLogApp` cria o `PersistenceController` do banco principal e o `DependencyContainer`. O histórico opcional de atividades tem um banco local separado.
2. Três `Scene`s são declaradas: `WindowGroup(id: "dashboard")`, `MenuBarExtra` (estilo `.window`, aparência de popover) e `Settings`.
3. O app roda como agente de UI (`LSUIElement = YES`): sem ícone no Dock, residente apenas na Menu Bar.
4. Todas as telas recebem o mesmo `DependencyContainer` via `.environment(\.dependencies, ...)`, garantindo uma única fonte de verdade para repositórios e serviços.

## Fluxo do Timer

Regras de negócio centralizadas em `TimerService`:

- Apenas **uma sessão pode estar com status `.running`** em todo o app.
- `start(project:)` fecha (pausa) a sessão em execução atual, se houver, e cria uma **nova** `Session` para o projeto informado — cada intervalo iniciado/pausado é uma sessão independente (ex.: 08:00–09:15, 10:30–12:00).
- `pause()` fecha a sessão atual com status `.paused` e zera o estado ativo.
- `resume()` só continua a última sessão global quando ela está pausada e não há timer em execução. A retomada pelo detalhe do projeto exige que o último intervalo daquele projeto esteja pausado e o projeto não esteja arquivado. A validação consulta o estado persistido; sessões concluídas não são retomadas. Continuar cria um novo intervalo a partir de agora, sem contabilizar a pausa.
- `stop()` fecha a sessão atual com status `.completed`.
- `addManualSession(...)` valida (via `ValidationService`) e verifica sobreposição de horário (via `SessionRepository.hasOverlap`) antes de inserir. No formulário manual, conflitos mostram projeto e intervalo, considerando todos os projetos. Uma sugestão oferece o horário livre mais próximo no mesmo dia, preservando a duração (em empate, prefere o posterior). O botão “Usar horário sugerido” apenas ajusta o formulário; Salvar revalida os horários. Quando não cabe no dia, o formulário informa a ausência de horário livre.
- A coleta de atividades para durante bloqueio, repouso e inatividade. O Assistente exige confirmação para pausar o cronômetro de trabalho.
- `switchProject` e `reassign` validam o ciclo e a disponibilidade do destino. `SessionRepository.saveReconciliation` grava a origem e o destino juntos e desfaz a operação se a gravação falhar.

## Fluxo do Menu Bar

- `MenuBarLabelView`: mostra apenas o ícone quando não há timer ativo; mostra `"<projeto> • <tempo>"` quando há.
- `MenuBarPopoverView`: projeto atual + tempo + iniciar/pausar/encerrar, projetos favoritos/recentes (início rápido de timer), tempo total do dia, atalhos para Dashboard/Configurações/Sair. Também registra os atalhos globais (Carbon HotKey API) na primeira exibição.

## Fluxo de Persistência

- `PersistenceController` mantém o banco principal de projetos, sessões, faturas e configurações.
- `ActivityRepository` usa outro `ModelContainer`, sem CloudKit. Intervalos, vínculos e regras locais ficam fora do backup JSON e da sincronização entre Macs. As sessões que o usuário confirma seguem as regras normais do banco principal.
- Consultas usam `#Predicate`/`FetchDescriptor` do SwiftData. **Atenção:** comparar um enum (`SessionStatus`/`ProjectStatus`) diretamente dentro de `#Predicate` provocou uma falha em tempo de execução nesta toolchain (Xcode 26 SDK); nesse caso específico (`SessionRepository.fetchActiveSession`) a filtragem é feita em memória após um fetch simples.

## Decisões arquiteturais

- **Sem dependências de terceiros para funcionalidades nativas:** atalhos globais usam a Carbon Event Manager API (`RegisterEventHotKey`) em vez de bibliotecas como KeyboardShortcuts, pois essas funcionalidades têm equivalente nativo direto. A única exceção consciente é o **Sparkle** (ver abaixo), adotado por não haver alternativa nativa da Apple para autoatualização fora da Mac App Store.
- **Exportação Excel sem biblioteca externa:** gerada como SpreadsheetML 2003 XML (`.xml` com `progid="Excel.Sheet"`), formato nativamente aberto pelo Excel sem depender de bibliotecas de geração de `.xlsx`.
- **Backup em JSON:** `BackupService` exporta/importa projetos, sessões, comentários, faturas, presets, preferências e atalhos. Preserva os IDs, aceita backups antigos e importa tudo em uma transação, mantendo a persistência SwiftData como fonte de verdade em tempo de execução.
- **`#Index` do SwiftData removido dos models:** a mesma toolchain apresentou uma falha (`Can't create an index element with composite property`) ao declarar índices sobre propriedades baseadas em enum. Os índices foram removidos; para o volume de dados de uso pessoal (milhares de projetos, centenas de milhares de sessões) o impacto é aceitável, mas é um ponto a revisitar em versões futuras do SDK.
- **Atualizações via Sparkle.** O botão **Verificar atualizações…** em Configurações → Atualizações consulta `appcast-v2.xml` a partir do build 15. As atualizações ficam no GitHub Releases e usam a chave EdDSA da conta `WorkLog-updates-v2` no Chaveiro do macOS. A checagem é iniciada pelo usuário.
- **App Sandbox desativado (`ENABLE_APP_SANDBOX = NO`):** necessário porque um app sandboxed não pode se autossubstituir como o instalador padrão do Sparkle exige (isso demandaria os XPC services de instalação sandboxed do Sparkle). Como o app já não é distribuído pela Mac App Store, essa é a configuração padrão usada por apps atualizados via Sparkle.

## Testes

- `WorkLogTests` usa Swift Testing e cobre cronômetro, períodos, relatórios, faturamento, backup, sincronização e atividades. Os testes de coleta usam eventos e dados sintéticos. O processo de testes em Debug usa o banco principal em memória e não inicia o monitoramento do Mac.
- `WorkLogUITests` (XCTest/XCUITest): smoke test de lançamento do app. **Limitação conhecida:** a execução de UI Tests neste ambiente falha por incompatibilidade de Team ID de assinatura entre o app principal e o runner de testes gerado automaticamente pelo Xcode — uma limitação de ambiente local (sem Apple Developer Team configurado), não do código. Ao abrir o projeto em um Mac com uma conta de desenvolvedor configurada no Xcode, isso é resolvido automaticamente pelo "Automatically manage signing".

## Como executar

1. Abra `WorkLog.xcodeproj` no Xcode.
2. Selecione o scheme **WorkLog** e o destino **My Mac**.
3. Rode com `Cmd+R`. O app aparecerá apenas na Menu Bar (sem ícone no Dock).

## Sincronização entre Macs pelo iCloud Drive

1. Ative o iCloud Drive nos Macs usando a mesma conta Apple.
2. Em **Configurações → Sincronização**, escolha uma pasta no iCloud Drive.
3. Abra o WorkLog no outro Mac e selecione a mesma pasta. O app cria o diretório
   `WorkLog Sync` dentro dela para guardar o histórico de alterações.

O acesso normal à pasta escolhida não exige Apple Developer Program pago,
CloudKit ou servidor. O banco SwiftData continua local em cada Mac; não mova o
banco SQLite para a pasta compartilhada. Os arquivos de sincronização usam o
espaço disponível na sua conta iCloud e contêm os dados dos registros: escolha
uma pasta cujo acesso corresponda à privacidade desejada.

O WorkLog verifica a pasta automaticamente enquanto está aberto. **Verificar
agora** faz uma verificação neste Mac; a última verificação local não confirma
que outro Mac recebeu os arquivos. O transporte pelo iCloud pode demorar.
Sem rede, espaço ou acesso à pasta, os dados locais são preservados e o app
mostra o problema para uma nova tentativa. É possível continuar trabalhando
offline e combinar as alterações quando a pasta estiver disponível novamente.

Projetos, sessões pausadas/encerradas, comentários, faturas, presets de relatório
e dados do emissor entram na sincronização. Sessões com cronômetro em execução
permanecem locais até serem pausadas ou encerradas. Preferências de máquina e
atalhos permanecem em cada Mac.

Edições concorrentes aparecem como conflitos nessa aba. Você pode manter a
versão deste Mac ou escolher uma versão preservada, identificada por data e
Mac; exclusões são indicadas explicitamente. A data não determina sozinha qual
versão deve prevalecer. Faturas com números repetidos mostram uma ação para
atribuir um novo número a uma delas, preservando os demais dados.

**Alterar pasta** inicia uma nova integração sem apagar os dados locais ou os
arquivos anteriores. **Desativar sincronização** também preserva os dados e os
arquivos. O histórico de operações fica retido; não há compactação automática.

## Como compilar (linha de comando)

```bash
xcodebuild -project WorkLog.xcodeproj -scheme WorkLog -configuration Debug -destination 'platform=macOS' build
```

## Como rodar os testes

```bash
xcodebuild -project WorkLog.xcodeproj -scheme WorkLog -destination 'platform=macOS' test -only-testing:WorkLogTests
```

## Como gerar um Release

```bash
xcodebuild -project WorkLog.xcodeproj -scheme WorkLog -configuration Release -destination 'platform=macOS' archive -archivePath build/WorkLog.xcarchive
```

Ou, no Xcode: **Product → Archive**, depois **Distribute App → Copy App** (ou o método de distribuição desejado) no Organizer.

## Como publicar uma atualização (Sparkle)

```bash
make publish VERSION=1.1.0
```

O script confere se a chave no Chaveiro corresponde à chave pública do app, compila o próximo build em Release, assina o ZIP e acrescenta a versão a `appcast-v2.xml`. Publique o ZIP no GitHub Releases antes de enviar o feed atualizado para `main`. Confirme a atualização em uma versão instalada que já consulte o novo feed.

## Versão Windows (`desktop-windows/`)

O diretório [`desktop-windows/`](desktop-windows/README.md) traz o port completo para Windows (Electron + React + TypeScript + `node:sqlite`), incluindo:

- **Barrinha superior estilo Notch compacta** (`112 × 18 px` parada / `144 × 22 px` com timer ativo, expandindo ao passar o mouse para `368 px`), com opção de alternar para o modo Bandeja (Tray) em **Configurações → Geral**.
- **Mesmas regras de negócio e backup v3 compatível** com a versão macOS (ciclos de sessão, moedas por projeto, relatórios CSV/Excel/PDF, faturamento `FAT-NNNN`, atalhos globais e pausa por inatividade).
- **Build automático para Windows:** o workflow [`.github/workflows/windows-desktop.yml`](.github/workflows/windows-desktop.yml) gera os artefatos `WorkLog-Setup-<versão>.exe` e `WorkLog-Portable-<versão>.exe` em `windows-latest`. Para rodar localmente:

```bash
cd desktop-windows
npm ci
npm test
npm run build
npm run dist:win   # Em máquina Windows para gerar o instalador .exe
```
