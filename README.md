# HabitToll

Aplicación nativa para macOS (Swift 6 + SwiftUI), que bloquea uno o varios sitios de distracción elegidos por el usuario y los desbloquea temporalmente solo cuando cumple sus propios hábitos.

El sistema opera bajo un diseño **fail-closed** (bloqueo por defecto): sin una ventana de desbloqueo activa y verificada, los sitios comprometidos permanecen bloqueados, incluso tras cierres inesperados, corrupción del estado local o reinicios del equipo.

---

## Principio de Premack

HabitToll está diseñada sobre el **principio de Premack** (psicología conductual): una conducta de alta probabilidad y recompensa inmediata (entrar a redes sociales o sitios de distracción) funciona como reforzador contingente de conductas de menor probabilidad inicial pero alto valor a largo plazo (hábitos elegidos por cada persona).

El flujo de v2 permite personalizar ese «peaje» conductual desde el primer inicio:

1. **Onboarding de hábitos personalizados:** al abrir la app por primera vez, el usuario define sus propios hábitos (con sugerencias opcionales).
2. **Múltiples recompensas simultáneas (y múltiples sitios por recompensa):** cada recompensa configura un título, uno o varios hosts raíz a bloquear en conjunto (protegiendo dominios críticos del sistema), una regla de cumplimiento y una duración de desbloqueo compartida. Al cumplir los hábitos requeridos, la recompensa pasa a estar disponible y el usuario decide exactamente cuándo desbloquearla:
   - **Diaria con tiempo limitado:** al completar los hábitos requeridos hoy y pulsar **Desbloquear**, libera todos los sitios de la recompensa por los minutos elegidos.
   - **Diaria por el resto del día:** al completar los hábitos requeridos hoy y pulsar **Desbloquear**, libera todos los sitios de la recompensa hasta medianoche.
   - **Periódica semanal o mensual:** al alcanzar el número de días cumplidos por hábito dentro de la semana o el mes y pulsar **Desbloquear**, libera los sitios de la recompensa por el resto de ese día.
3. **Contratos de compromiso:** cada recompensa define una duración total (p. ej. 1 semana, 1 mes, 3 meses) con opción de renovación. Mientras el compromiso está activo, no se puede borrar ni debilitar la recompensa ni eliminar hábitos vinculados a ella.
4. **Rebloqueo automático:** al vencer la ventana de desbloqueo, el bloqueo vuelve a aplicarse con la app abierta, cerrada o tras reiniciar macOS.

---

## Infraestructura y arquitectura

HabitToll separa el dominio puro de la interfaz y de la frontera privilegiada de macOS sin dependencias externas (solo Swift Standard Library, Foundation, Darwin y SwiftUI).

```text
HabitTollApp (SwiftUI, usuario local)
  ├── TollViewModel (@MainActor) + AppDelegate (Timer 1s / didWake)
  ├── OnboardingView / DashboardView / RewardEditorSheet
  ├── TollEngineService (cola serial en segundo plano)
  │     └── Core.TollEngine (reglas v2, compromisos, SystemDomainPolicy)
  │           ├── FileStateStore ──► ~/Library/Application Support/HabitToll/state.json
  │           └── Blocker.DynamicHostsBlocker ──► UnixSocketHelperClient
  │                                                     │
  │                       /var/run/habittoll-helper.sock (JSON framing + getpeereid)
  ▼                                                     ▼
HabitTollHelper (LaunchDaemon, root)
  ├── UnixSocketHelperServer (autenticación UID + deadline monotónico + concurrencia acotada)
  ├── HelperCoordinator (cola serial compartida entre socket y reconciliador)
  │     ├── StateBackedDomainPolicyExecutor (valida .block/.unblock contra estado + ledger root)
  │     ├── FileCommittedHostsLedger (/var/backups/habittoll/committed-hosts.json, 0600 atómico)
  │     ├── LocalHostsOperationExecutor
  │     │     ├── FileSystemHostsStore (flock + backup en /var/backups/habittoll + copyfile/rename)
  │     │     │     └── /etc/hosts (solo bloque # HABIT-TOLL START ... # HABIT-TOLL END)
  │     │     └── SystemDNSFlusher (/usr/bin/dscacheutil + /usr/bin/killall -HUP mDNSResponder)
  │     └── TollDaemonReconciler (reconciliación inicial + cada 15s; fail-closed tras reinicios)
```

### Módulos del paquete

| Módulo | Ruta | Responsabilidad |
|--------|------|-----------------|
| `Core` | `Sources/Core` | Motor `TollEngine`, hábitos personalizados, recompensas diarias/semanales/mensuales, contratos de compromiso, historial local, `SystemDomainPolicy` y contratos (`Clock`, `HostBlocking`, `StateStore`). Sin dependencias del sistema. |
| `Blocker` | `Sources/Blocker` | Validación estricta de dominios, expansión de presets/subdominios/ccTLD, `DynamicHostsBlocker`, edición aislada de `# HABIT-TOLL START/END` (IPv4 `0.0.0.0` + IPv6 `::`), transacciones con `flock`, preservación de metadatos y flush DNS. |
| `HelperCore` | `Sources/HelperCore` | Protocolo IPC sobre Unix domain socket, autenticación por peer UID (`getpeereid`), `StateBackedDomainPolicyExecutor`, `FileCommittedHostsLedger`, `FileStateStore` acotado (`O_NOFOLLOW`/`S_IFREG`) y `TollDaemonReconciler`. |
| `HabitTollHelper` | `Sources/Helper` | Ejecutable del `LaunchDaemon` con `/etc/hosts` y `/var/backups/habittoll` fijados en código (nunca configurables por el cliente). |
| `HabitTollApp` | `Sources/App` | Interfaz macOS en SwiftUI (textos en español): onboarding guiado, panel de hábitos diarios, tarjetas independientes por recompensa, contratos de compromiso con renovación y estado de verificación explícito (`.unverified` / `.confirmed`). |
| `Tests` | `Tests/*` | Pruebas unitarias XCTest (`CoreTests`, `BlockerTests`, `HelperTests`, `AppTests`). Nunca modifican `/etc/hosts`, el firewall ni `/Library/LaunchDaemons`. |

### Garantías clave de seguridad

- **Protección de dominios críticos:** `Core.SystemDomainPolicy` impide bloquear dominios esenciales de Apple/macOS, iCloud, PKI/OCSP, NTP y sufijos locales reservados (`.local`, `.localhost`, `.localdomain`, `.arpa`, `.home.arpa`, `.internal`) tanto en el alta como en el helper.
- **Ledger durable propiedad de `root`:** el helper registra los hosts comprometidos y su vencimiento en `/var/backups/habittoll/committed-hosts.json` (`0600` atómico) antes de autorizar cualquier desbloqueo, garantizando rebloqueo *fail-closed* al reiniciar incluso si `state.json` fue borrado, corrompido o manipulado.
- **Integridad de `/etc/hosts`:** toda escritura se serializa con `flock`, crea un respaldo previo en `/var/backups/habittoll`, preserva líneas externas y metadatos del archivo, y falla cerrado ante marcadores malformados.

---

## Guía rápida: build, instalación y restauración

> **Requisitos:** macOS 13 o superior y Swift 6 (Xcode o Xcode Command Line Tools). Todos los comandos se ejecutan desde la raíz del repositorio.

### 1. Compilar y ejecutar pruebas (sin privilegios)

Las pruebas usan relojes inyectables, directorios y sockets temporales; nunca tocan `/etc/hosts`.

```bash
swift test
swift build -c release --product HabitTollHelper
swift build -c release --product HabitTollApp
```

### 2. Empaquetar e instalar `HabitToll.app` o generar el `.dmg` (Apple Silicon)

- **Instalar directo en `/Applications`:** genera `HabitToll.app` (con ícono, barra de menú, inicio al encender opcional, helper embebido y firma local ad-hoc) y la instala en `/Applications`:

  ```bash
  ./scripts/build-app.sh --install
  ```

- **Generar instalador `.dmg` descargable (Apple Silicon `arm64`):** crea `dist/HabitToll-<version>-arm64.dmg` (con `HabitToll.app`, acceso directo a `Applications` e instrucciones) y su checksum `.sha256`:

  ```bash
  ./scripts/build-dmg.sh --version 1.0.0
  ```

> **Nota sobre descargas desde internet (Gatekeeper):** los `.dmg` firmados localmente (ad-hoc, sin notarización de Apple) activan la advertencia de Gatekeeper al abrir la app descargada por primera vez. Tras arrastrar `HabitToll.app` a `Applications`, autorízala en **Ajustes del Sistema → Privacidad y seguridad** o ejecuta `xattr -dr com.apple.quarantine /Applications/HabitToll.app`.

### 3. Instalar o actualizar el helper privilegiado (`LaunchDaemon`)

Este paso instala el binario en `/Library/PrivilegedHelperTools/com.habittoll.helper`, crea el plist en `/Library/LaunchDaemons/com.habittoll.helper.plist` asociado a tu usuario local y levanta el servicio.

Desde la app instalada en `/Applications` (sin depender del repositorio):

```bash
sudo "/Applications/HabitToll.app/Contents/Resources/scripts/install-helper.sh"
```

O desde la raíz del repositorio en desarrollo:

```bash
sudo ./scripts/install-helper.sh
```

> **Importante al actualizar:** la versión con múltiples sitios por recompensa persiste el campo `hosts` (lista) en `state.json`. Un `HabitTollHelper` instalado de una versión anterior no puede decodificar ese formato y fallará cerrado (*fail-closed*) por diseño; siempre recompila y ejecuta `install-helper.sh` junto con la actualización de `HabitTollApp`.

### 4. Ejecutar la aplicación

Abre **HabitToll** desde Spotlight o `/Applications/HabitToll.app` (`open /Applications/HabitToll.app`). Al cerrar la ventana principal, la app permanece activa en la barra de menú de macOS con el estado y el contador en vivo.

En desarrollo también puedes ejecutarla con `swift run HabitTollApp`.

### 5. Restaurar `/etc/hosts` y desinstalar el helper

- **Quitar el bloqueo de `/etc/hosts`** (crea un respaldo previo, elimina únicamente el bloque `# HABIT-TOLL START ... # HABIT-TOLL END` y vacía la caché DNS):

  ```bash
  sudo ./scripts/restore-hosts.sh
  ```

- **Restaurar desde un respaldo específico** (útil si los marcadores de `/etc/hosts` quedaron dañados):

  ```bash
  ls -la /var/backups/habittoll
  sudo ./scripts/restore-hosts.sh --from-backup /var/backups/habittoll/<archivo>.bak
  ```

- **Desinstalar el `LaunchDaemon`** (detiene el servicio y elimina el binario, el plist y el socket):

  ```bash
  sudo ./scripts/uninstall-helper.sh
  ```

### Checklist de verificación

- [ ] `swift test -Xswiftc -warnings-as-errors` pasa en verde sin advertencias.
- [ ] `sudo ./scripts/install-helper.sh` confirma el inicio del servicio y la creación de `/var/run/habittoll-helper.sock`.
- [ ] Al abrir `HabitTollApp` por primera vez, el onboarding permite definir hábitos personalizados y configurar recompensas con compromiso.
- [ ] `sudo ./scripts/restore-hosts.sh` restaura el acceso y conserva las entradas externas de `/etc/hosts`.
