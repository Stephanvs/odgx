# odgx

Odgx is a GPU rendered UI framework for native apps in Odin. It runs on Windows, macOS, and Linux.

## Repository layout

This repository holds every odgx project. Each project has its own top-level folder and keeps its own toolchain files there, so the root holds no build configuration.

| Folder | Holds |
| --- | --- |
| [`odgx/`](odgx/README.md) | The library, its tests, its examples, and its task runner. |
| [`site/`](site/README.md) | The website and the documentation. |

Each folder's README says how to build and test it.

## Use it from an application

Odin finds a library through a collection. Add this repository as a git submodule and point the `odgx` collection at its `odgx/` folder:

```sh
git submodule add git@github.com:Stephanvs/odgx.git vendor/odgx
odin build src -collection:odgx=vendor/odgx/odgx
```

The application then imports packages such as `"odgx:ui"` and `"odgx:host"`.

## License

odgx is released under the [MIT license](LICENSE).
