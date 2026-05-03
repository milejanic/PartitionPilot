# PartitionPilot

Interaktivna PowerShell skripta za particionisanje Windows diskova. Sama dijagnostikuje stanje diska, prepoznaje tipičan scenario, predloži najbolje rešenje i izvrši ga uz potvrdu — sve u terminalu, bez GUI-ja.

> 🇬🇧 English version: [README.md](README.md)

**Verzija:** 0.1
**Licenca:** MIT
**Testirano na:** Windows 10/11, PowerShell 5.1+
**Fajl:** `src/Invoke-PartitionPilot.ps1`

---

## Sadržaj

1. [Brzo pokretanje](#brzo-pokretanje)
2. [Šta skripta radi](#šta-skripta-radi)
3. [Scenariji koje prepoznaje](#scenariji-koje-prepoznaje)
4. [Meni opcije](#meni-opcije)
5. [Default pravila za podelu](#default-pravila-za-podelu)
6. [Parametri komandne linije](#parametri-komandne-linije)
7. [DryRun mod](#dryrun-mod)
8. [Premestanje Recovery particije (Scenario B)](#premestanje-recovery-particije-scenario-b)
9. [Log fajlovi](#log-fajlovi)
10. [Bezbednosni mehanizmi](#bezbednosni-mehanizmi)
11. [Trouble-shooting](#trouble-shooting)
12. [Tipičan radni proces (workflow)](#tipičan-radni-proces-workflow)
13. [Pregled funkcija u skripti](#pregled-funkcija-u-skripti)
14. [Roadmap](#roadmap)

---

## Brzo pokretanje

**Najjednostavnije** — bilo koji PowerShell prozor (čak i običan, neadministratorski):

```powershell
& "C:\put\do\Invoke-PartitionPilot.ps1"
```

Skripta će sama tražiti UAC potvrdu i ponovo se pokrenuti kao Administrator.

**Pre nego što izvršiš stvarno** — uvek prvo pokreni `-DryRun` da vidiš šta bi uradila:

```powershell
& "C:\put\do\Invoke-PartitionPilot.ps1" -DryRun
```

**Sa parametrima (bez interakcije):**

```powershell
& "C:\put\do\Invoke-PartitionPilot.ps1" -DiskNumber 0 -SystemSizeGB 500 -DataLetter D -DataLabel "Podaci" -AutoConfirm
```

---

## Šta skripta radi

Tipična upotreba je posle clone-a manjeg diska na veći (npr. 256 GB → 1 TB), ali pokriva i druge slučajeve.

**Faze izvršavanja:**

1. **Pre-flight** — proverava admin prava, ako nije Admin sama se ponovo pokreće sa UAC promptom.
2. **Skeniranje diskova** — `Get-Disk` sa svim relevantnim podacima, automatski filtrira virtualne i offline diskove.
3. **Izbor diska** — auto-predlog ako postoji jasan kandidat (jedan disk sa puno nealociranog ili sistemski disk), inače pita.
4. **Detaljna analiza** — particije sa offsetima, GPT type GUID-i, identifikacija nealociranih regiona (početak / sredina / kraj), provera koliko C: može da se proširi (`Get-PartitionSupportedSize`).
5. **Klasifikacija scenarija** — automatski prepoznaje A–E (videti dole).
6. **Predlog rešenja + meni** — pokazuje plan, daje meni opcija.
7. **Plan + potvrda** — eksplicitno prikazuje šta će se desiti, traži kucanu potvrdu.
8. **Izvršavanje korak po korak** — sa progress porukama i error handlingom.
9. **Verifikacija** — prikazuje novo stanje (particije + volumeni).
10. **Logovanje** — sve operacije u log fajl za audit.

---

## Scenariji koje prepoznaje

### A) Clone Expand
**Kada:** sav nealocirani prostor je odmah iza C: particije (klasičan post-clone scenario).
**Kako prepoznaje:** ima C:, ima slobodnog prostora na kraju (>10% diska), ništa ne stoji između C: i kraja diska.
**Predlog:** resize C: na predloženu veličinu + nova particija (D:) u ostatku.

### B) Recovery Blocks
**Kada:** OEM Recovery particija sedi odmah iza C: i blokira proširenje (čest slučaj sa fabričkim Windows instalacijama).
**Kako prepoznaje:** Recovery particija sa offsetom < 100 MB iza kraja C:, plus slobodan prostor na kraju diska.
**Predlog:** premesti Recovery na kraj diska (bezbedna procedura, videti niže) + resize C: + nova D:.

### C) Multi Partition
**Kada:** disk već ima više particija (C: + neka data + možda nealocirano), ali nije fully utilized.
**Predlog:** napravi novu particiju u nealociranom prostoru (ne dira postojeće).

### D) Empty Disk
**Kada:** prazan, neinicijalizovan disk (sirovi NVMe, nova ploča).
**Predlog:** GPT inicijalizacija + jedna ili više particija po izboru.

### E) Other
**Kada:** layout ne odgovara nijednom šablonu.
**Predlog:** automatski prebacuje u napredni mod gde sam izvodiš pojedinačne komande.

---

## Meni opcije

Posle prikaza scenarija i predloga, dobijaš meni:

| Opcija | Šta radi |
|---|---|
| 1 | **Prihvati predlog** (default) — primenjuje automatski plan iz scenarija |
| 2 | **Custom split** — sam unosiš veličinu sistemske particije |
| 3 | **Sve na sistemski disk** — proširi C: na maksimum, ne pravi novu particiju |
| 4 | **Samo nova particija** — ne diraj C:, samo napravi novu particiju u slobodnom prostoru |
| 5 | **Napredno** — pojedinačne komande (resize / new / delete / format / change letter / move recovery) |
| 0 | **Izlaz** — bez ikakvih promena |

### Napredni mod (opcija 5)

Pojedinačne operacije:
1. Resize C:
2. Nova particija u nealociranom
3. Obriši particiju (oprez — traži kucanu potvrdu `OBRISI`)
4. Premesti Recovery na kraj
5. Format particiju
6. Promeni slovo / label
7. Prikaži disk ponovo

---

## Default pravila za podelu

Ako ne zadaš `-SystemSizeGB`, skripta predlaže na osnovu ukupne veličine diska:

| Ukupna veličina diska | Predlog |
|---|---|
| ≤ 500 GB | Sve na sistemsku particiju (jedan particion, manji disk) |
| 500 – 1000 GB | 50/50 split (sistem + podaci) |
| > 1000 GB | 500 GB sistem + ostatak za podatke |

Pravila se nalaze u funkciji `Get-SuggestedSplit` i lako se menjaju.

---

## Parametri komandne linije

| Parametar | Tip | Default | Opis |
|---|---|---|---|
| `-DiskNumber` | int | -1 (pita) | Broj diska iz `Get-Disk` |
| `-SystemSizeGB` | int | 0 (auto-predlog) | Veličina sistemske particije u GB |
| `-DataLetter` | char | `D` | Slovo nove data particije |
| `-DataLabel` | string | `Podaci` | Label nove data particije |
| `-Scenario` | string | `Auto` | Forsiraj A/B/C/D/E (preskoči auto-detekciju) |
| `-AutoConfirm` | switch | off | Preskoči interaktivne potvrde (za automation) |
| `-DryRun` | switch | off | Suvi prikaz — ne menja ništa |

**Primeri:**

```powershell
# Interaktivno (preporučeno za prvi put)
.\Invoke-PartitionPilot.ps1

# Automatizovano: disk 0, sistem 500 GB, bez interakcije
.\Invoke-PartitionPilot.ps1 -DiskNumber 0 -SystemSizeGB 500 -AutoConfirm

# Forsiraj scenario B (premesti Recovery)
.\Invoke-PartitionPilot.ps1 -DiskNumber 0 -Scenario B -SystemSizeGB 600

# Suvi prikaz svega bez izvršavanja
.\Invoke-PartitionPilot.ps1 -DryRun

# Drugačije slovo i label
.\Invoke-PartitionPilot.ps1 -DataLetter F -DataLabel "Klijenti"
```

---

## DryRun mod

`-DryRun` flag pravi simulaciju:

- Sve dijagnostičke komande se izvršavaju (read-only).
- Klasifikacija scenarija se izvodi normalno.
- Plan se generiše i prikazuje.
- **Ali destruktivni koraci se ne izvršavaju** — umesto njih se ispisuje `[DRY-RUN] preskačem izvršavanje`.

Idealno za:
- Prvu proveru na novoj mašini.
- Demo / dokumentovanje "evo šta bi se desilo".
- Provera da li je layout dovoljno standardan da automatski plan radi.

---

## Premestanje Recovery particije (Scenario B)

Ovo je delikatna operacija — radi se kad fabrička Recovery particija sedi iza C: i ne da da se C: proširi. Skripta sledi standardnu Microsoft proceduru:

1. **`reagentc /info`** — proveri trenutnu lokaciju WinRE.
2. **`reagentc /disable`** — eksportuje `WinRE.wim` u `C:\Windows\System32\Recovery\` (sigurnosna kopija).
3. **`Remove-Partition`** — obriši staru Recovery particiju iza C:.
4. **`Resize-Partition`** — proširi C: na željenu veličinu, ostavljajući 1 GB rezerve na kraju diska.
5. **`New-Partition`** — napravi novu particiju na samom kraju (1 GB), sa GPT type Recovery (`{de94bba4-06d1-4d40-a16a-bfd50179d6ac}`).
6. **`Format-Volume`** — NTFS, label "Recovery".
7. **`diskpart gpt attributes=0x8000000000000001`** — postavi atribute (no-drive-letter + platform-required).
8. **`reagentc /enable`** — aktiviraj WinRE u novoj lokaciji (kopira nazad `WinRE.wim`).

**Bezbednost:** WinRE.wim ostaje u `C:\Windows\System32\Recovery\` i posle aktivacije, tako da postoji backup čak i ako nešto ne ide po planu sa novom particijom. Ako `reagentc /enable` ne uspe, sistem se i dalje boot-uje — samo Recovery (F8 boot menu) neće raditi dok se ne popravi.

**Veličina rezerve** se kontroliše konstantom `$RECOVERY_RESERVE_MB` (default 1024 MB = 1 GB). Windows 11 standardno traži ~750 MB, 1 GB je bezbedna gornja granica.

---

## Log fajlovi

Sve operacije se loguju u:

```
C:\ProgramData\PartitionTool\logs\partition_YYYY-MM-DD_HH-mm-ss.log
```

Svaki run pravi novi log. Format:

```
=== Particionisanje pokrenuto 2026-05-02_14-30-15 ===
[14:30:15] [INFO] PARTITION WIZARD
[14:30:15] [INFO] Log: C:\ProgramData\PartitionTool\logs\partition_2026-05-02_14-30-15.log
[14:30:18] [INFO] STEP 1/2 Resize C: na 500 GB
[14:30:22] [INFO]   [OK] uspešno
...
```

Korisno za audit kad se radi na više mašina (klijenti, kolege). Logovi ostaju lokalno — ne idu nigde dok ih ručno ne pošalješ.

---

## Bezbednosni mehanizmi

- **Whitelist princip** — skripta dira samo ono što je eksplicitno u planu, nikad ne briše "po rasporedu".
- **Filter offline / unhealthy diskova** — ignoriše sve što nije `OperationalStatus = Online` i `HealthStatus = Healthy`.
- **Filter virtualnih diskova** — `BusType = File Backed Virtual` se preskače (Hyper-V VHDX-evi i sl.).
- **DryRun** — `-DryRun` flag zaustavlja sve destruktivne komande, ostaje samo dijagnostika.
- **Dvostruka potvrda za brisanje** — `Remove-Partition` u naprednom modu traži kucanje reči `OBRISI` (ne samo "da").
- **Try/catch oko svake akcije** — greška u jednoj operaciji ne ostavlja sistem u nedefinisanom stanju, izlazi sa porukom.
- **Validacija pre resize-a** — `Get-PartitionSupportedSize` se poziva pre nego što se traži veličina, da bi se znalo da li je tražena veličina uopšte moguća.
- **Backup WinRE pre Recovery move-a** — `reagentc /disable` automatski pravi sigurnosnu kopiju.

---

## Trouble-shooting

### "Nije moguće proširiti C: na X GB"
**Uzrok:** nešto blokira proširenje — najčešće Recovery particija iza C:.
**Rešenje:** ako je Scenario B nije auto-detektovan, pokreni sa `-Scenario B`.

### `reagentc /disable` vraća "is already disabled"
**Bezbedno** — skripta to detektuje i nastavlja. Znači da je WinRE već bio isključen (česta posle inplace upgrade Windows-a).

### Skripta otvori novi prozor i odmah se zatvori
**Uzrok:** UAC elevation otvara novu sesiju koja ne nasleđuje `-NoExit`. Na nekim sistemima `Start-Process -Verb RunAs` ima specifičan ponašanje.
**Rešenje:** ručno otvori PowerShell kao Administrator (desni klik → Run as administrator), pa pokreni skriptu odande.

### "Slovo D je zauzeto"
**Rešenje:** ili pokreni sa `-DataLetter F` (drugo slovo), ili u naprednom modu prvo promeni slovo postojećoj D: particiji.

### Skripta detektuje pogrešan scenario
**Rešenje:** forsiraj sa `-Scenario A/B/C/D` ili koristi napredni mod (`-Scenario E` ili izbor 5 iz menija).

### Posle Recovery move-a F8/WinRE ne radi
**Rešenje:**
```powershell
reagentc /info
reagentc /enable
```
Ako i dalje ne radi, WinRE.wim je još u `C:\Windows\System32\Recovery\` — može ručno da se postavi:
```powershell
reagentc /setreimage /path C:\Windows\System32\Recovery
```

### "Get-PartitionSupportedSize: SizeMax = 0"
**Uzrok:** najčešće znači da nemaš admin prava ili nešto blokira proširenje.
**Rešenje:** pokreni kao Administrator i pokreni skriptu ponovo.

---

## Tipičan radni proces (workflow)

**Scenario: dobio si novi laptop sa Windows-om, klonirao stari disk.**

1. Boot-uj sa novog diska, proveri da Windows radi.
2. `Win + X` → Windows PowerShell.
3. Pokreni:
   ```powershell
   & "C:\Users\TI\Downloads\Invoke-PartitionPilot.ps1" -DryRun
   ```
4. Pogledaj plan koji je napravila skripta — da li scenario odgovara stvarnosti?
5. Ako odgovara, pokreni bez `-DryRun`:
   ```powershell
   & "C:\Users\TI\Downloads\Invoke-PartitionPilot.ps1"
   ```
6. UAC → Yes → odaberi opciju 1 (prihvati predlog) ili 2 (custom split).
7. Otkucaj `da` za potvrdu.
8. Sačekaj — resize C: traje 30 sekundi do par minuta zavisno od veličine.
9. Verifikacija na kraju pokazuje novo stanje. **Restart nije potreban** za pristup novoj particiji.
10. (Opciono) Restart-uj da se Windows uveri da je sve fino.

**Provera kasnije:**
```powershell
Get-Volume | ft DriveLetter, FileSystemLabel, FileSystem, Size, SizeRemaining
```

---

## Pregled funkcija u skripti

Skripta je modularna — svaka funkcija ima jasnu odgovornost. Korisno ako želiš da je proširiš:

| Funkcija | Šta radi |
|---|---|
| `Test-Administrator` | Provera admin prava |
| `Invoke-SelfElevate` | UAC re-launch sa originalnim parametrima |
| `Get-DiskOverview` | Lista svih relevantnih diskova |
| `Get-FreeRegions` | Identifikuje nealocirane regione (start/middle/end) |
| `Find-RecoveryPartitions` | Sve Recovery particije na disku |
| `Get-DiskScenario` | Klasifikacija A/B/C/D/E sa razlogom |
| `Get-SuggestedSplit` | Default pravila za split |
| `Select-Disk` | Auto-predlog ili manuelni izbor |
| `Show-DiskDetails` | Lepo formatiran prikaz layout-a |
| `Move-RecoveryToEnd` | Premesti Recovery na kraj (Scenario B) |
| `Invoke-ResizeC` | Resize sistemske particije |
| `Invoke-NewDataPartition` | Nova particija + format |
| `Invoke-InitializeDisk` | GPT init praznog diska |
| `Build-Plan` | Generiše plan za zadati scenario |
| `Show-Plan` | Prikaz plana pre potvrde |
| `Invoke-Plan` | Izvršavanje plana korak po korak |
| `Show-Menu` / `Run-Advanced` | Interaktivni meniji |
| `Initialize-Log` / `Write-Log` | Log infrastruktura |
| `Confirm-Yes` | Standardizovana potvrda |
| `Invoke-Step` | Wrapper za akcije sa DryRun podrškom |
| `Main` | Glavni tok |

---

## Roadmap

**v0.1 (trenutno):**
- Scenariji A–E sa auto-detekcijom
- Interaktivni i parametrizovan mod
- DryRun
- Recovery move (Scenario B)
- Log fajlovi

**v0.2 (planirano):**
- Multi-disk operacije (npr. premesti particiju sa diska A na disk B).
- BitLocker detekcija — ako je C: encrypted, mora prvo `manage-bde -unlock` pre resize-a, skripta još to ne hvata.
- Storage Spaces detekcija — preskoči disk koji je deo pool-a.
- ReFS opcija (za data particije).

**v1.0 (skill paket):**
- Pretvaranje u Cowork skill: `SKILL.md` + `scripts/` + `references/scenarios/`.
- Poziv preko Claude-a: "imam novi disk, klonirao sam ga" → skill se aktivira.
- Telemetrija (lokalna) — koliko puta je svaki scenario pokrenut, koje greške se pojavljuju, da bi se default-i poboljšali kroz vreme.

**v2.0 (idealno):**
- Linux verzija (parted/gdisk equivalent).
- macOS verzija (diskutil) — manje korisno, ali realna potreba ako mešaš platforme.

---

## Licenca

Lično korišćenje, bez garancije. Pre svake destruktivne operacije pokreni `-DryRun`. Ako se nešto pokvari, log fajl je u `C:\ProgramData\PartitionTool\logs\`.

---

*Ako naletiš na scenario koji skripta ne hvata dobro, javi — dodajemo u v0.2.*
