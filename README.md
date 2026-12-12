# bsl-ts-mode

[![CI](https://github.com/gotoss08/bsl-ts-mode/actions/workflows/ci.yml/badge.svg)](https://github.com/gotoss08/bsl-ts-mode/actions/workflows/ci.yml)

Emacs major mode for 1C:Enterprise modules (BSL, `.bsl`) and OneScript (`.os`),
built on tree-sitter.

![A module with a highlighted query](examples/screenshot.png)

- **Highlighting** of BSL in Russian and English, in any letter case.
- **Queries inside strings** are highlighted as queries: keywords, functions,
  `&Parameters`.
- **Indentation** that works while you type. It is computed from the text, not
  from the syntax tree, so a half-typed `Если … Тогда` does not break it.
- **Navigation**: `imenu` for procedures, functions and regions (`#Область`),
  `C-M-a` / `C-M-e` by procedure.
- **[BSL Language Server](https://github.com/1c-syntax/bsl-language-server)**
  through eglot: diagnostics, hover, references.

## Requirements

- Emacs 30.1 or newer built with tree-sitter;
- git and a C compiler, to build the grammars;
- optionally, BSL Language Server.

## Installation

```elisp
(use-package bsl-ts-mode
  :vc (:url "https://github.com/gotoss08/bsl-ts-mode" :rev :newest)
  :mode "\\.\\(?:bsl\\|os\\)\\'")
```

Then build the grammars once:

```
M-x bsl-ts-install-grammars
```

They come from
[alkoleft/tree-sitter-bsl](https://github.com/alkoleft/tree-sitter-bsl), pinned
to a tested release.

## Language server

Open a module and run `M-x eglot`. The server is looked up in this order:

1. `bsl-ts-lsp-command`, if set;
2. the newest server downloaded by the VS Code extension *Language 1C (BSL)*;
3. `bsl-language-server` in `PATH`.

To run a jar:

```elisp
(setq bsl-ts-lsp-command '("java" "-jar" "/path/to/bsl-language-server-exec.jar"))
```

The server indexes the whole project. On a full configuration (about 6000
modules) that took some 15 seconds and 2.6 GB of memory, so it is not started
automatically. Suggested settings:

```elisp
(use-package eglot
  :ensure nil
  :defer t
  :custom
  ;; Free the memory when the last module is closed.
  (eglot-autoshutdown t)
  :config
  ;; A full configuration has tens of thousands of directories.  Above the
  ;; default limit the server does not see changes made outside Emacs.
  (setq eglot-max-file-watches 50000))
```

<details>
<summary>Emacs 31.1: the last buffer is not closed on the first try</summary>

With `eglot-autoshutdown`, if the server does not answer the shutdown request in
time, eglot signals `(wrong-type-argument number-or-marker-p nil)` and
`kill-buffer` is aborted. The server is already stopped by then, so the error
can be ignored:

```elisp
(with-eval-after-load 'eglot
  (define-advice eglot-shutdown (:around (fn &rest args) ignore-timeout-bug)
    (condition-case nil
        (apply fn args)
      (wrong-type-argument nil))))
```

</details>

### Fewer diagnostics

By default the server reports a lot of style issues.
[`examples/bsl-language-server.json`](examples/bsl-language-server.json) turns
off checks of formatting, regions, mandatory descriptions and complexity
metrics, and keeps those that point to likely errors. Copy it to
`~/.bsl-language-server.json` for all projects, or to
`.bsl-language-server.json` in the root of one.

## Options

| Variable | Default | Meaning |
|---|---|---|
| `bsl-ts-indent-offset` | `4` | Width of one indentation level (tabs are used) |
| `bsl-ts-lsp-command` | `nil` | Server command line; `nil` finds it automatically |
| `bsl-ts-lsp-vscode-directory` | `~/.config/Code/…` | Where VS Code keeps the servers; the default is for Linux |
| `bsl-ts-lsp-max-heap` | `"2g"` | Java heap limit; set to `nil` on Windows, where `env` is missing |

## Known limitations

- The query grammar does not parse every query. Names that are also keywords,
  such as `Ссылка`, cause errors; highlighting mostly survives them.
- Only strings that start with `ВЫБРАТЬ`, `SELECT`, `УНИЧТОЖИТЬ` or `DROP` are
  treated as queries, not fragments joined with `+`.
- Developed and tested on Linux only.

## Development

```
make grammars   # once
make compile test
```

## License

GPL-3.0-or-later. The grammars are a separate project under the MIT license.
