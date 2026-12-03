# TestDeck – Modello dati

Persistenza: **SQLite via GRDB**, file `~/Library/Application Support/TestDeck/testdeck.sqlite`. Le migrazioni sono versionate con `DatabaseMigrator` (`v1_projects`, `v2_tests`, …) e mai modificate dopo il rilascio. I test usano un `DatabaseQueue()` in memoria.

Principio guida: **l'identità di un test è separata dai suoi risultati**. La struttura del progetto (suite, file, casi) si salva una sola volta e si aggiorna con la discovery. I run puntano a essa tramite `test_case.id`, senza duplicare la struttura a ogni esecuzione.

## 1. Entità e tabelle

Gli step indicano quando la tabella viene introdotta.

### Progetti (step 4, migrazione `v1_projects`)
```
project_group      id, name, sortOrder
project            id, groupId? (FK → project_group, ON DELETE SET NULL), name,
                   path (unique, realpath), isFavorite, colorHex?, createdAt, lastOpenedAt?
```
- I "workspace" della specifica sono i **gruppi** della sidebar, come i `SidebarGroup` di LaraDeck. Eliminare un gruppo non elimina i progetti: diventano "Ungrouped".
- `path` è normalizzato con `realpath`, quindi la stessa cartella raggiunta via symlink non viene aggiunta due volte.
- Rimuovere un progetto cancella solo la riga nel DB: i file del progetto non vengono toccati.
- Editor e terminale preferiti sono globali (UserDefaults, Settings › General), non per progetto.

### Discovery e framework (tabelle introdotte con lo storico, step 11)
La discovery (step 5–6) è calcolata in memoria a ogni apertura, con cache per file: costa pochi ms. Le tabelle seguenti nasceranno quando i risultati dovranno puntare a un'identità di test persistente.
```
framework_installation  id, projectId, frameworkId ("phpunit"|"pest"|…), version,
                        binaryPath, configPath?, detectedAt
test_suite              id, projectId, installationId, name, directories (JSON)
test_file               id, projectId, suiteId?, relativePath, contentHash, lastScannedAt
test_case               id, projectId, fileId, stableId (unique per project),
                        className?, name, line?, groups (JSON), isDataset,
                        isFavorite, removedAt?
```
- `stableId` segue le regole di FRAMEWORK_DRIVERS.md §5.
- I test che spariscono dalla discovery ricevono `removedAt`: non vengono cancellati, così lo storico resta valido.
- `contentHash` serve alla scansione incrementale: si riparsano solo i file cambiati.

### Ambienti (step 7, migrazione `v2_execution_profiles`)
```
execution_profile   id, projectId (FK → project, ON DELETE CASCADE), name,
                    kind ("local"|"dockerCompose"|"sail"|"dockerContainer"), isDefault,
                    phpBinary?, workingDirectory?, environment (JSON),
                    composeFiles (JSON), service?, container?, containerUser?, containerPath?,
                    timeoutSeconds?, extraArguments (JSON), preCommands (JSON),
                    postCommands (JSON), maxParallel?, createdAt
```
- **Herd, Valet e Homebrew non sono tipi di profilo**, ma origini diverse del binario PHP di un profilo `local`. `PHPLocator` le elenca: PATH, `/opt/homebrew/opt/php@*`, Herd e Herd Lite. I link rotti vengono scartati e i duplicati (stesso realpath) tenuti una volta sola.
- **Sail** è un preset di Compose: servizio `APP_SERVICE` (da `.env`, default `laravel.test`), utente `sail`, percorso `/var/www/html`. I comandi passano da `docker compose exec`, non da `vendor/bin/sail`, così gli argomenti non attraversano uno script bash.
- **Path mapping**: `containerPath` è la root del progetto nel container (`CommandBuilder.mapPath`).
- **Segreti rifiutati**: `ProfileStore.save` rifiuta le variabili con nomi da segreto, che devono restare in `.env.testing` o nel container. Niente Keychain finché non serviranno credenziali vere (SSH, CI).
- Un solo `isDefault` per progetto. Alla prima scansione vengono creati i profili suggeriti (`ProfileSuggestions`): Sail o Compose, poi PHP locale.
- `preCommands`, `postCommands` e `maxParallel` sono nel modello ma si potranno modificare solo dallo step 8, quando verranno usati.
- **SSH e "SSH remoto"** sono rimandati alla Fase 3.

### Esecuzioni e storico (step 11, migrazione `v3_history`, implementata)
Implementazione effettiva:
```
test_run     id (UUID, anche la cartella Runs/<id>), projectId (FK cascade), profileId?, profileName,
             scope (JSON di RunScope, per "Run Again"), scopeTitle, isFullRun, status, statusDetail?,
             exitCode?, startedAt, finishedAt?, durationMs?, command, gitBranch?, gitSha?, gitDirty?,
             total/passed/failed/errored/skipped/incomplete/risky, outputDirectory
test_result  id, runId (FK cascade), testId, dataset?, name, status, durationMs?, assertions?, message?,
             details?, expected?, actual?, failureType?, className?, file?, line?, isDiscovered
```
- **Ultimo stato di ogni test**: `ROW_NUMBER() OVER (PARTITION BY testId, dataset ORDER BY startedAt DESC)`. Ripristina l'Explorer e Run Failed dopo un riavvio.
- **Regressioni**: test falliti nel run il cui risultato precedente era `passed`.
- **Retention**: gli ultimi N run per progetto (Settings › General, default 200). I run più vecchi vengono cancellati con i loro risultati e le loro cartelle, ma solo dentro `Runs/`.
- Le tabelle `test_case`/`test_file` non servono: l'identità del test è il suo `testId` stabile, la struttura viene dalla discovery.

#### Progetto iniziale (sostituito dalla versione sopra)
```
test_run       id (UUID), projectId, runConfigurationId?, profileId?, trigger
               ("manual"|"rerunFailed"|"config"|"watch"), scope (JSON della selezione),
               isFullRun, status, startedAt, finishedAt?, durationMs?, exitCode?,
               command (JSON argv), gitBranch?, gitSha?, gitDirty?,
               counts: total, passed, failed, errored, skipped, incomplete, risky
run_task       id, runId, frameworkId, order, status, exitCode?, durationMs?,
               stdoutPath?, stderrPath?, junitPath?
test_result    id, runId, taskId, testCaseId?, stableId, name, status, durationMs?,
               assertions?, datasetKey?, message?, filePath?, line?
test_error     id, resultId, kind ("failure"|"error"), exceptionClass?, message,
               expected?, actual?, stackTrace (JSON di frame {file,line,function})
```
- `isFullRun` distingue l'ultimo run completo da quelli parziali, usato dalla dashboard.
- `testCaseId` è nullable: un risultato non associato a un test scoperto non va perso.
- L'output grezzo (stdout/stderr/JUnit) sta su file in `Application Support/TestDeck/Runs/<runId>/`: il DB contiene solo il percorso. Questo tiene leggero il database e semplifica la retention.
- Indici: `test_result(testCaseId, runId)`, `test_result(runId, status)`, `test_run(projectId, startedAt)`, `test_run(projectId, gitBranch)`.

### Run Configurations (step 12, migrazione `v4_run_configurations`, implementata)
```
run_configuration  id, projectId (FK cascade), name, profileId? (FK → execution_profile, SET NULL = profilo predefinito),
                   stopOnFailure, steps (JSON: [{id, name?, scope: RunScope, extraArguments}]), sortOrder, createdAt
test_run          + configurationId?, configurationName?   ("Run Again" rilancia la configurazione)
```
- I passi sono una colonna JSON e non una tabella separata: si modificano sempre tutti insieme e l'ordine è quello dell'array.
- Il nuovo ambito `RunScope.group` diventa `--group <nome>`.
- **Export**: JSON con `schemaVersion: 1`, senza ID e senza percorsi assoluti (gli ambiti usano percorsi relativi al progetto); il profilo è indicato per nome. All'import il profilo viene cercato per nome, altrimenti si usa il predefinito.
- **Esecuzione**: un solo run con più passi di test. Ogni passo ha la propria etichetta in console e il proprio report JUnit (`junit.xml`, `junit-2.xml`…), letto alla fine del passo. L'esito è fallito se fallisce un passo qualunque; con `stopOnFailure` i passi successivi vengono saltati, ma i comandi "after" del profilo girano comunque.

#### Progetto iniziale (sostituito)
```
run_configuration       id, projectId, name, stopOnFailure, profileId?, sortOrder
run_configuration_task  id, configurationId, order, frameworkId, scope (JSON),
                        extraArguments (JSON), continueOnFailure
```
Export/import: JSON con `schemaVersion`, senza ID locali, senza percorsi assoluti né segreti.

### Coverage (step 14, migrazione `v5_coverage`, implementata)
```
coverage_report  id, runId (unique, FK → test_run cascade), projectId (FK cascade), format, driver?, createdAt,
                 linesTotal, linesCovered, methodsTotal?, methodsCovered?, branchesTotal?, branchesCovered?
coverage_file    id, reportId (FK cascade), path, data (JSON: CoverageFile con le righe coperte e scoperte)
project          + coverageThreshold? (0…1)
run_configuration + collectCoverage
```
- **Dati mancanti = `nil`, mostrati come "N/A"**. La Clover di PHPUnit ha sempre `conditionals="0"`, quindi i branch risultano "non disponibili" e non 0%.
- **Regressioni**: file la cui coverage delle righe scende rispetto al report precedente dello stesso progetto.
- **Più passi con coverage**: i report vengono uniti; una riga è coperta se la copre almeno un passo.

#### JavaScript (step 22, migrazione `v11_js_unit`)
```
coverage_report  + language ("php" | "js"); runId senza FK: punta a test_run (PHP) o a e2e_run (Vitest / Jest)
trigger          coverage_report_test_run_delete, coverage_report_e2e_run_delete (mantengono la cascata)
e2e_run          framework = "cypress" | "vitest" | "jest" (stesso schema, outcomes = [CypressOutcome])
```
La tabella è stata ricreata (procedura SQLite: nuova tabella, copia, drop, rename) perché SQLite non permette di togliere una foreign key.

#### Progetto iniziale (sostituito)
```
coverage_report  id, runId, format ("clover"|"cobertura"|"lcov"), generatedAt,
                 linesTotal?, linesCovered?, branchesTotal?, branchesCovered?,
                 methodsTotal?, methodsCovered?, rawPath
coverage_file    id, reportId, relativePath, linesTotal?, linesCovered?,
                 branchesTotal?, branchesCovered?, uncoveredLines (JSON, compresso)
coverage_threshold id, projectId, scope ("total"|"path"), path?, minLinePercent
```
**Dati mancanti = `NULL`, mai 0.** Se un report non ha i branch, la UI mostra "N/D".

### Fasi successive
`test_artifact`, `quality_gate`, `quality_gate_result`, `integration`. Git resta calcolato al volo da `DeckGit` e salvato solo come snapshot nel `test_run` (branch, SHA, dirty), senza tabelle dedicate finché non servono confronti avanzati.

## 2. Tipi Swift (TestDeckKit)
- Ogni tabella corrisponde a una `struct` `Codable, FetchableRecord, PersistableRecord, Sendable, Identifiable`.
- Stati: `enum TestStatus: String, Codable { notRun, queued, running, passed, failed, error, skipped, incomplete, risky, cancelled }`. `notRun`, `queued` e `running` esistono solo in memoria; nel DB finiscono gli stati finali.
- L'albero dell'Explorer (`TestNode`) è un tipo **di sola vista**, costruito da `test_suite`, `test_file` e `test_case`, a cui si sovrappone l'ultimo stato noto (query sull'ultimo `test_result` per `testCaseId`).

## 3. Retention
Impostazioni future: numero massimo di run per progetto e spazio massimo per gli artifact. La pulizia cancella i run più vecchi (in cascata nel DB) e le relative cartelle `Runs/<runId>/`. Non tocca mai il run completo più recente.
