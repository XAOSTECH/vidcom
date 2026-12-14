
## [0.1.1] - 2026-12-14

### Added
- add local review and YOLO workflow
- add resumable training export stack
- add general model discovery and downloads
- add headless CLI consent automation
- automate gated access request flow
- add gated community weight installer
- add mock API and repeatable batch safeguards
- add confirmation and model feedback flow
- add vertical horizontal and dual formats
- add named API and OAuth profiles

### Fixed
- remediate py/multiple-definition alert #7
- remediate py/redundant-comparison alert #8
- remediate py/unused-import alert #9
- remediate cpp/integer-multiplication-cast-to-long alert #10
- remediate cpp/integer-multiplication-cast-to-long alert #14
- remediate cpp/integer-multiplication-cast-to-long alert #15
- remediate cpp/integer-multiplication-cast-to-long alert #20
- remediate cpp/world-writable-file-creation alert #21
- remediate cpp/world-writable-file-creation alert #22
- remediate cpp/world-writable-file-creation alert #23
- remediate cpp/guarded-free alert #24
- remediate cpp/guarded-free alert #26
- resolve CodeQL alert #27
- apply ShellCheck, shfmt and CodeQL remediation
- load dotenv EOF and diagnose gated access
- plug in dotenv file and HF_REPO_ACCESS_TOKEN
- require stable banner-elimination evidence
- verify TensorRT NVENC and YOLO weight
- initialise OCR arguments before use
- repair FFprobe and duration handling
- repair sudo CUDA and project paths
- ensure sudo compatability with cuda in path
- make test scripts executable
- apply automated ShellCheck and CodeQL remediation

### Changed
- chore: humanise hard-wrapped comments and prose chore: humanise hard-wrapped comments and prose
- chore(dc-init): load workflows,actions,docs
- chore(workflows): update source-resolved action dependencies
- chore(gitignore): expand browser-data cases
- chore(gitignore): expand redundant (user-oriented) dotenv case
- perf(fortnite): reduce OCR scan and fix killcounter crop
- test(pipeline): add live VOD coverage
- chore(dc-init): update workflows,actions,docs

## [0.1.0] - 2026-11-10

### Added
- add --continue flag to control progress resume in detect-fortnite.py
- add automatic progress saving and resume to detect-fortnite.py for long video support

### Changed
- chore(dc-init): update workflows,actions,docs
- chore(README+dc-init): move to docs/ + update workflows, actions, docs
- chore: humanise hard-wrapped comments and prose
- chore(dc-init): update workflows,actions
- Fortnite OCR: only count highlights when kill counter increments (true kill detection)
- Fortnite OCR: reduce polling to every 3 seconds (0.33fps) for efficient kill counter detection
- Fortnite kill counter: add confirmed region and robust extraction script with image enhancement for OCR reliability
- Pipeline: OCR stack install, player filter, and Fortnite OCR integration; training script updates
- Fix incompatible pointer type in OrtValue Run call for GCC 15
- chore: update actions + workflows
- chore: convert American spellings to British English
- chore(dc-init): load workflows,actions
- chore(dc-init): update workflows and actions

