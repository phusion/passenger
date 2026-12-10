# Path checks when running as root

When Passenger runs as root, it writes some files by path: its log file, the file descriptor log file, and PID files. Passenger Standalone also reads the app's Passengerfile.json, whose options name binaries, templates and file paths that root then uses. If a non-root user can modify a directory on the way to such a file, they can put a symlink there and make root write to (or read from) any file, for example appending to `/etc/ld.so.preload`. So in these cases Passenger refuses to start, instead of only logging a warning.

## The rule

A directory is root-controlled if:

- it is owned by root,
- it is not world-writable,
- it is only group-writable if its group is one of the *trusted system groups*: root, wheel, adm or syslog. Only administrators are in these groups. Trusting them keeps common system directories usable, such as Ubuntu's `/var/log` (`root:syslog 775`), which the default Apache and Nginx error logs are in. Groups that don't exist are skipped. Some systems report a missing group as a lookup error such as `ENOENT` instead of "not found" (see getgrnam_r(3)), so those errors are treated as "not found" too: skipping a group can only make the check stricter.

The file's own directory and every directory above it must be root-controlled. Both the path as written and the path with symlinks resolved are checked. Sticky directories (such as `/tmp`) are accepted above the file's own directory, because other users can't replace entries there that they don't own. They are not accepted as the file's own directory, because there another user can create the file name first, as a symlink.

Only normal Unix permissions are checked, not ACLs.

## Where it is enforced

The rule is implemented twice, and the two implementations must stay in sync:

- C++: `findDirModifiableByNonRoot()` and `checkPathSafeForRootWrite()` in `src/cxx_supportlib/FileTools/PathSecurityCheck.h`.
- Ruby: `ConfigUtils.find_dir_modifiable_by_non_root` in `src/ruby_supportlib/phusion_passenger/standalone/config_utils.rb`.

Both have a variant that takes the trusted users and groups as parameters (`findDirModifiableByOthers()`, `find_dir_modifiable_by_others`), so that unit tests can run without root.

The checks run in these places:

- **LoggingKit** checks the log file and file descriptor log file before opening them. This covers agent startup and the `reopen_logs` API, which returns `INSECURE_LOG_FILE_LOCATION` if a directory has come under a non-root user's control since startup.
- **The Watchdog and Core** check their PID files before writing them.
- **The Nginx module** checks the log file before it opens it during Nginx startup, before the Watchdog starts.
- **Passenger Standalone** checks the PID and log file at startup, because with the Nginx engine Nginx writes them, not the agents. It also refuses a Passengerfile.json (or passenger-standalone.json) unless the file itself and its directories are root-controlled. That file can set many options that make root run or write things, so it is refused as a whole rather than option by option.
- **`passenger-config reopen-logs`** checks the log file before asking the agents and Standalone's Nginx to reopen it.

The instance registry directory and spawn directory use a related but older check, `isPathProbablySecureForRootUse()`, which also checks the directory itself and accepts sticky directories anywhere. That is fine for those directories, because Passenger only creates entries with unpredictable names in them (see [Secure handling of temp files](SecureTempFileHandling.md)).

## What is deliberately not checked

Under Apache and Nginx, the Core and the web server module read the app's Passengerfile.json too, but only for `app_start_command` and `app_supports_kuria_protocol`. The app's own user is expected to control that file, so it is not required to be root-controlled. Instead, `parseAppLocalConfigFile()` limits what it reads and rejects values that could inject headers.

Per-app log files (`passenger_app_log_file`) are not covered by these checks.
