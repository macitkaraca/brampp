# MCP tool contract

**Version 1.4**

The tools an assistant sees. A build may implement a subset — a Linux build with no
Homebrew equivalent for some service can omit it — but a tool that *is* present must
carry this name, these arguments and this permission scope.

Transport is JSON-RPC 2.0 over HTTP `POST`, bound to loopback only, off until the user
enables it.

## Permission scopes

Each scope is set independently to **no access**, **read**, or **read + write**.
Two layers, both required:

1. A tool the user has not permitted is **absent from `tools/list`**.
2. If it is called anyway, `tools/call` refuses it.

Filtering the list alone is not enough — a client that remembers tool names from an
earlier session would otherwise still reach them.

### Domains

| Tool | Access |
| --- | --- |
| `list_domains` | read |
| `create_domain` | write |
| `update_domain` | write, destructive |
| `set_domain_enabled` | write, destructive |
| `health_check` | read |
| `start_app` | write |
| `stop_app` | write, destructive |
| `app_status` | read |

Creating a domain writes an `/etc/hosts` entry, a certificate and a vhost; the hosts entry is written first. If it, the site folder or the vhost cannot be written, no record and no vhost may be left behind, and the hosts lines added for that name must be rolled back; they may stay only if the user declines that prompt. The site folder and the certificate may stay. Only a user answering on screen may choose to continue without the hosts entry. If the certificate cannot be issued, the domain is created over plain HTTP. Enabling an existing domain completes even if the hosts entry cannot be written, and the answer must say so.

`list_domains` returns every setting `update_domain` can write, at least when it differs from the default.

Site settings follow three rules:

- PHP limits given for one domain must not reach another. Sending them with the request (`PHP_VALUE`) is not acceptable: the value stays in the shared worker and leaks into the next site it serves.
- Turning on HTTP/2 may need a different server mode, as with Apache's `prefork`. That takes a full restart, at most once, and the tool description must say so. A graceful reload is not a substitute: Apache exits. If the server does not come back, the previous configuration must return and the domain stays on HTTP/1.1.
- A value the web server or PHP rejects must leave every site running with the previous configuration.

### Services

| Tool | Access |
| --- | --- |
| `service_status` | read |
| `start_service` | write |
| `stop_service` | write, destructive |
| `install_service` | write |
| `restart_service` | write, destructive |

Starting and stopping must verify that the process on the port is the one being managed. Killing whatever holds a port is not acceptable.

Before a web server is started or restarted its configuration must be checked. A restart stops the running server first, so with a broken file no site would come back: the server is left alone and the reply carries the server's own error line. A package that its source no longer installs is refused, and the refusal says so.

### Databases

| Tool | Access |
| --- | --- |
| `db_list` | read |
| `db_create` | write |
| `db_export` | write |
| `db_import` | write, destructive |
| `db_query` | read, destructive |
| `db_tables` | read |
| `db_describe` | read |

`db_query` runs **one** statement, at one of three levels:

| Level | Statements | Requires |
| --- | --- | --- |
| read | `SELECT`, `SHOW`, `DESCRIBE`, `EXPLAIN`, `TABLE`, `VALUES`, `WITH` — a `WITH` or `EXPLAIN ANALYZE` that contains a data-changing statement takes that statement's level | read permission; runs in a read-only transaction whatever the flags |
| write | `INSERT`, `UPDATE`, `REPLACE`, `MERGE` | write permission and `allow_write` |
| destructive | everything else (`DELETE`, DDL, `GRANT`, unknown keywords) | write permission, `allow_write` **and** `allow_destructive` |

Statements that reach the filesystem (`LOAD_FILE`, `INTO OUTFILE`, `LOAD DATA`, `COPY`, `pg_read_file`, `lo_import`…) are refused whatever the flags. So are MySQL's versioned comments (`/*! … */`), because whether their content runs depends on the server version. The destructive level is not a sandbox: a stored routine created there can reach whatever the server can.

On PostgreSQL a read-only transaction does not stop `EXPLAIN ANALYZE CREATE TABLE … AS`, or functions such as `pg_terminate_backend` and `pg_reload_conf`. Those are at the destructive level.

An implementation must not rely on parsing alone:

- The statement must never reach the client program as text — not on its command line and not as script input. `mysql` runs shell commands given as `\!`, and argument encoding differs per platform. On MySQL/MariaDB, send it as a hex literal and let the server compile it with `PREPARE`, which accepts a single statement.
- A read-only transaction is a second barrier, not the first: MariaDB 13 executes `DROP TABLE` inside one.
- Text is UTF-8 in both directions, independent of the process locale.

A successful write reports the affected row count.

### Logs

| Tool | Access |
| --- | --- |
| `read_log` | read |
| `read_domain_log` | read |

`read_log` reads the application's own console. `source: "file"` must reach further back than the in-memory buffer.

### Sharing

| Tool | Access |
| --- | --- |
| `list_shares` | read |
| `start_share` | write |
| `stop_share` | write, destructive |

Defaults to **no access** — the only scope that does. These tools put a local site on the public internet.

`start_share` returns as soon as the address is known. The address opens only once it is in DNS, and `list_shares` must say whether that has happened. Ask the zone's authoritative server first; a resolver asked too early remembers the missing name and hides the address after it appears.

With `password`, the tunnel must not open until a request that looks as if it came through the tunnel is answered with 401, and the same request with the right user name and password is not. `username` is optional; the reply always names the user name, because the browser asks for both. If the site is already shared without a password, the call is refused. It is also refused when the web server ties the password to the folder and another site in the same folder is shared with a different login: opening it would lock out that site's visitors. The refusal names that site. The password never appears in a log or a reply, and it must not reopen what is closed to tunnel visitors anyway, such as phpMyAdmin. A password that arrives as a number is converted. Any other wrong type is refused, and so is an argument the tool does not know, such as `pass`: silently ignoring one would open the site without a password.

With `minutes` (1–1440) the share closes by itself. On a share that is already open the time restarts from now, and `list_shares` says when it will close. A share is refused while the web server has not loaded the site's latest settings, because the address would show a different site. A tunnel must never outlive the application, not even when it crashes.

## What a refusal must say

When a call is refused on permission grounds the message names the scope and the level
it needs. An assistant that is told only "denied" will retry, or try to reach the same
end another way — usually by shelling out, which is exactly what the permission was for.

## Skills

Two skill files ship with the app and describe these tools to the assistant:
`mcptools` (general) and `brampp_mysql` (databases). They are part of the contract —
a build that changes tool behaviour updates them in the same commit.
