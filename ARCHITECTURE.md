# TestDeck – Architettura

TestDeck è un'app macOS nativa (SwiftUI) per configurare, eseguire e analizzare test software, con Laravel (PHPUnit/Pest) come primo ecosistema. Fa parte della suite Deck insieme a **LaraDeck** e **AgentDeck** e ne segue le convenzioni.

> Stato: Fase 0 (documentazione). MCP, funzioni AI, coding agent e integrazioni CI/CD sono **fuori scope** in questa fase.

## 1. Analisi dell'ecosistema esistente

| | LaraDeck (`~/Works/laradeck`) | AgentDeck (`~/Works/AgentDeck`) | **TestDeck (scelta)** |
|---|---|---|---|
| Target | macOS 14 | macOS 14 | **macOS 14** |
| Swift | 5.0 + `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` | 6.0 | **6.0** (strict concurrency) |
| Progetto | xcodeproj, cartelle sincronizzate | xcodeproj + package locale `AgentDeckKit` | **xcodeproj + package locale `TestDeckKit` + package `DeckKit`** |
| Stato | `@Observable AppState` unico, `.environment` | `@Observable AppModel` unico | **`@Observable AppState` + servizi** |
| Layout | `NavigationSplitView`, `List` nativa, toolbar di sistema, `LogPanel` in basso | HStack custom, header custom | **come LaraDeck** |
| Persistenza | JSON (`ProjectStore`) | JSON (`StateStore`) | **SQLite via GRDB** + UserDefaults |
| Processi | `ProcessManager` (PTY, `setpgid`), `RuntimeResolver` | quasi nulla (rimanda al Terminale) | **`DeckProcess` derivato da LaraDeck, API `AsyncStream`** |
| Git | `GitRepositoryService` (solo branch) | nessuna | **`DeckGit`** (branch, SHA, dirty, file modificati) |
| Test | XCTest (target app + package) | Swift Testing (nel package) | **Swift Testing nei package** |
| Aggiornamenti | Sparkle | Sparkle | Sparkle (in una fase successiva) |
| Sandbox | off (Developer ID) | off | **off** + hardened runtime |

Non esiste ancora codice condiviso tra LaraDeck e AgentDeck. TestDeck introduce **DeckKit** (vedi §3). Il codice utile di LaraDeck viene copiato e adattato in DeckKit. **LaraDeck e AgentDeck non vengono modificati.** In futuro potranno adottare DeckKit, previa autorizzazione esplicita.

### Perché GRDB e non JSON/SwiftData
Lo storico delle esecuzioni cresce in fretta: migliaia di `TestResult` per run, centinaia di run. Servono query aggregate (durata media, tasso di fallimento per test, flaky), indici e migrazioni esplicite.
- I file JSON non reggono questo volume.
- SwiftData dà poco controllo su query aggregate e migrazioni.
- GRDB è SQLite puro, testabile con un DB in memoria, con `ValueObservation` per aggiornare la UI.

Configurazioni e preferenze restano semplici. Le preferenze UI stanno in UserDefaults e `@AppStorage`, come in LaraDeck.

## 2. Layout dei repository

```
~/Works/DeckKit/                      Swift package condiviso (nuovo)
  Package.swift                       tools 6.0, .macOS(.v14)
  Sources/DeckDesign/                 tema, token, componenti SwiftUI
  Sources/DeckProcess/                ProcessRunner, RuntimeResolver, ShellEnvironment
  Sources/DeckGit/                    GitService
  Tests/…

~/Works/testdeck/
  TestDeck.xcodeproj
  TestDeck/                           target app (solo UI + wiring)
    TestDeckApp.swift
    App/                              AppState, AppDelegate
    UI/<Feature>/                     Sidebar, Projects, Overview, Explorer, Runner, History, …
  Packages/TestDeckKit/               logica pura, niente SwiftUI
    Sources/TestDeckKit/
      Model/                          entità normalizzate (vedi DATA_MODEL.md)
      Persistence/                    AppDatabase (GRDB), migrazioni, repository
      Discovery/                      ProjectScanner, parser composer/package/phpunit.xml/.env
      Drivers/                        FrameworkDriver, registry, PHPUnit, Pest
      Execution/                      ExecutionEngine, ExecutionProfile, CommandBuilder
      Results/                        TeamCityParser, JUnitParser
      Coverage/                       CloverParser, CoberturaParser
      Safety/                         DatabaseGuard
    Tests/TestDeckKitTests/
      Fixtures/                       progetti campione, output reali dei framework
  *.md                                questa documentazione
```

### Progetto Xcode
- `TestDeck.xcodeproj` è scritto a mano, senza xcodegen né Tuist, come nelle app sorelle. Usa le **cartelle sincronizzate** (objectVersion 77, come LaraDeck): basta aggiungere un file sotto `TestDeck/` perché entri nel target.
- Bundle id `it.brokenice.testdeck` (stesso schema di AgentDeck), team `9V7GQ329MP`, sandbox off, hardened runtime on.
- Target app in Swift 6 con `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` e approachable concurrency, come LaraDeck: le view e `AppState` sono sul main actor senza annotazioni. I package restano `nonisolated` di default.
- Lo scheme condiviso `TestDeck` esegue i test di `TestDeckKitTests` (`xcodebuild test`).
- In Debug, *Window › Design Gallery* (⌥⇧⌘G) apre la galleria dei componenti DeckDesign nell'app vera.

Regola: **tutto ciò che si può testare senza UI va in `TestDeckKit` o `DeckKit`**. Il target app contiene solo view, binding e wiring.

## 3. DeckKit

| Modulo | Origine | Contenuto |
|---|---|---|
| `DeckDesign` | LaraDeck `UI/Theme/*`, `UI/Components/*`; AgentDeck `StatTile`, `SectionCard` | `DeckTheme`, `DeckThemeStore`, `ThemeBackground`, `.deckCard()`, stili dei pulsanti, `StatusDot`, `NoticeBanner`, `HeaderBadge`, `DetailSection`, `FilterField`, `StatTile`, `SectionCard`, token di spaziatura e raggio, colori degli stati test |
| `DeckProcess` | LaraDeck `Services/ProcessManager.swift`, `Services/RuntimeResolver.swift` | `ProcessRunner` (`AsyncStream<ProcessEvent>`, process group, cancellazione, timeout, PTY opzionale), `RuntimeResolver` (env della login shell, override, `which`) |
| `DeckGit` | LaraDeck `Services/GitRepositoryService.swift` | `GitService`: branch, SHA, dirty, file modificati |

DeckKit non dipende da TestDeckKit e non contiene niente di specifico di TestDeck.

### Scelte in DeckProcess (differenze da LaraDeck)
- **`posix_spawn` + `POSIX_SPAWN_SETPGROUP`**: il figlio è capo del proprio process group *prima* di eseguire codice. LaraDeck chiama `setpgid` dopo `Process.run()`, e un figlio creato in quell'intervallo può sfuggire allo Stop. Con `POSIX_SPAWN_CLOEXEC_DEFAULT` il figlio non eredita i file descriptor dell'app; stdin è `/dev/null`.
- **Stop**: SIGTERM al gruppo e ai discendenti noti (via `sysctl`, come `signalProcessTrees` di LaraDeck), poi SIGKILL dopo `terminationGrace`. L'esito è distinto in `exited`, `cancelled` e `timedOut`.
- **Il handle resta vivo fino al `waitpid`**: niente zombie anche se il chiamante lo rilascia. Se il consumatore smette di leggere lo stream, il processo viene terminato.
- **Niente PTY** per ora: i runner di test non ne hanno bisogno (colori disattivati via flag). Si aggiunge quando servirà un processo interattivo.
- **`RuntimeResolver`** è un `actor`. Cerca prima nel `PATH` della login shell (`$SHELL -ilc`, letto con `env -0` dopo un marker, timeout 10 s) e poi nelle cartelle fisse. Così vince lo strumento che l'utente usa nel Terminale (es. Herd, nvm), mentre LaraDeck prova prima le cartelle fisse.
- **`GitService`** usa `GIT_OPTIONAL_LOCKS=0`, così non prende mai il lock dell'indice mentre l'utente lavora.

## 4. Moduli logici (TestDeckKit)

| Modulo (da specifica) | Implementazione | Step |
|---|---|---|
| Application Core | `AppState` (app) | 3 |
| Project Manager | `ProjectRepository` + UI Projects | 4 |
| Project Discovery Engine | `Discovery/ProjectScanner` → `DiscoveryReport` | 5 |
| Framework Registry | `Drivers/FrameworkRegistry` | 6 |
| Test Discovery Engine | metodo `discoverTests` dei driver | 6 |
| Environment Manager | `Execution/ExecutionProfile`, `EnvironmentValidator` | 7 |
| Execution Engine | `Execution/ExecutionEngine` (actor, coda) | 8 |
| Result Parser | `Results/*` | 9 |
| History Manager | `Persistence/RunRepository` | 11 |
| Configuration (Run Config) | `RunConfiguration` + repository | 12 |
| Safety | `Safety/DatabaseGuard` | 13 |
| Coverage Engine | `Coverage/*` | 14 |
| Configuration Engine (wizard) | `Setup/*` | 16 |
| Artifact, Reporting, Quality Gate, Integration | Fase 2–3 | – |
| MCP Server | fuori scope | – |

## 5. Flusso di un'esecuzione

```
UI (Run) → AppState.run(selection, profile)
   → DatabaseGuard.check(project, profile)            blocca o chiede conferma
   → driver.buildCommand(selection, profile)          [String] + env + cwd; niente stringhe shell concatenate
   → ExecutionEngine.enqueue(job)                     actor: coda, concorrenza, conflitti
       → ProcessRunner.run(...) → AsyncStream<ProcessEvent>
           stdout → TeamCityParser → TestEvent live → AppState (albero aggiornato)
           stdout/stderr grezzi → Console
       → exit → JUnitParser(file --log-junit) → risultati finali
   → RunRepository.save(run, results, git snapshot)
```

## 6. Concorrenza
- Swift 6, strict concurrency.
- UI e `AppState` stanno su `@MainActor`.
- `ExecutionEngine` è un `actor`. Parser e scanner sono funzioni pure, `Sendable`, eseguite fuori dal main actor.
- L'output dei processi arriva come `AsyncStream`. La UI lo riceve a blocchi (batch ogni ~50 ms) per restare reattiva con migliaia di righe.

## 7. Sicurezza (principi)
- L'importazione e la discovery **leggono soltanto** file. Nessun comando del progetto viene eseguito senza un'azione esplicita.
- I comandi sono costruiti come array di argomenti (`Process.arguments`), mai interpolati in una stringa di shell.
- Ogni modifica a file del progetto mostra prima un diff e chiede conferma (wizard).
- I valori di `.env` sono mascherati in UI e nei log (`*PASSWORD*`, `*SECRET*`, `*KEY*`, `*TOKEN*`).
- `DatabaseGuard` controlla il DB effettivo prima di ogni run (vedi DEVELOPMENT_GUIDELINES.md).
- Credenziali (fasi future) solo in Keychain.
