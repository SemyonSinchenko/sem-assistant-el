## Purpose

TBD

## Requirements

### Requirement: Automated org-roam sync
The system SHALL provide a cron-scheduled job to synchronize the `/data/org-roam` repository root to a remote GitHub repository. The sync MUST commit all changes under repository root (including notes subtree changes in `org-files/`) and push to `origin` using the SSH key mounted at `/root/.ssh`.

#### Scenario: Successful sync
- **WHEN** the cron job triggers
- **THEN** the system commits all tracked and untracked changes in `/data/org-roam` (respecting `.gitignore`) and pushes them to the remote repository
- **AND** note updates under `/data/org-roam/org-files/` are included

#### Scenario: Private paths never reach git
- **WHEN** the cron job triggers
- **THEN** before staging, the system adds `/notes/`, `/journal/` and `/digest/` to `.git/info/exclude` (not `.gitignore`, so orgnote-cli still publishes them) and removes any tracked copies from the index with `git rm -r --cached`, keeping the files on disk
- **AND** if this step fails, the sync aborts without staging, committing or pushing

#### Scenario: Sync with no changes
- **WHEN** the cron job triggers and there are no modifications in `/data/org-roam`
- **THEN** the system logs the skip and does not attempt to create an empty commit or push.
