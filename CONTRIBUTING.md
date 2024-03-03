# Contributing Guidelines

Generally, all types of contributions are welcome. Please note the following:

* Rebase onto the `dev` branch, or create a new branch for a specific topic. The `master` branch is reserved for releases.
* Avoid adding mandatory runtime dependencies to BDM, particularly executables not included in [coreutils][1], such as `sed`, `awk`, and `grep`.
* If dependencies must be added to enhance BDM's functionality, they should be optional, meaning BDM can still function without them.
* Ensure that all tests pass. Add or modify tests as needed.

If you have any uncertainties, please open an issue. :)

[1]:https://www.maizure.org/projects/decoded-gnu-coreutils/
