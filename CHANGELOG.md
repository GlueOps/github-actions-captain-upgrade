# Changelog

## [2.0.0](https://github.com/GlueOps/github-actions-captain-upgrade/compare/v1.5.0...v2.0.0) (2026-12-23)


### ⚠ BREAKING CHANGES

* callers must grant `id-token: write`, GlueKube ones too, or no run starts. Update the pin and the permission together (see `examples/captain-upgrade.yml`). Callers on older versions keep working.

### Features

* support EKS captains (cluster-type aws-eks), and upgrade Calico on them ([#24](https://github.com/GlueOps/github-actions-captain-upgrade/issues/24)) ([8b59c50](https://github.com/GlueOps/github-actions-captain-upgrade/commit/8b59c505e6e9d43806e0fd950405bd341441752c))

## [1.5.0](https://github.com/GlueOps/github-actions-captain-upgrade/compare/v1.4.0...v1.5.0) (2026-12-23)


### Features

* make the diff report readable and show CRD changes before approval ([#22](https://github.com/GlueOps/github-actions-captain-upgrade/issues/22)) ([1e60c2b](https://github.com/GlueOps/github-actions-captain-upgrade/commit/1e60c2b7c58b31e2c62468dd4c1ddfcaab7a366c))

## [1.4.0](https://github.com/GlueOps/github-actions-captain-upgrade/compare/v1.3.0...v1.4.0) (2026-12-23)


### Features

* run the slim codespaces image ([#20](https://github.com/GlueOps/github-actions-captain-upgrade/issues/20)) ([f4068f1](https://github.com/GlueOps/github-actions-captain-upgrade/commit/f4068f1259ea71af381acaf1a12459625aa97c46))

## [1.3.0](https://github.com/GlueOps/github-actions-captain-upgrade/compare/v1.2.0...v1.3.0) (2026-12-22)


### Features

* **deps:** update actions/checkout action to v7 ([#10](https://github.com/GlueOps/github-actions-captain-upgrade/issues/10)) ([5def30b](https://github.com/GlueOps/github-actions-captain-upgrade/commit/5def30b9f4f2bb8869cfe2a9431da9dd8376883e))
* **deps:** update actions/create-github-app-token action to v3.4.0 ([#9](https://github.com/GlueOps/github-actions-captain-upgrade/issues/9)) ([ce43d79](https://github.com/GlueOps/github-actions-captain-upgrade/commit/ce43d799ace462a18e84b951c8d9b29c1c798ca1))
* **deps:** update dependency ubuntu to v26 ([#11](https://github.com/GlueOps/github-actions-captain-upgrade/issues/11)) ([b12dbae](https://github.com/GlueOps/github-actions-captain-upgrade/commit/b12dbae171300f4b54f8533610e44b326468b2a4))


### Dependencies

* update rhysd/actionlint docker tag to v1.7.12 ([#6](https://github.com/GlueOps/github-actions-captain-upgrade/issues/6)) ([e49a49c](https://github.com/GlueOps/github-actions-captain-upgrade/commit/e49a49c08b29a2f3254732e45346063ba1831a13))

## [1.2.0](https://github.com/GlueOps/github-actions-captain-upgrade/compare/v1.1.1...v1.2.0) (2026-12-21)


### Features

* pull the codespaces image through the ghcr.repo.gpkg.io proxy ([#17](https://github.com/GlueOps/github-actions-captain-upgrade/issues/17)) ([72214cb](https://github.com/GlueOps/github-actions-captain-upgrade/commit/72214cb70225e96e0b460d79865a0461f3402782))

## [1.1.1](https://github.com/GlueOps/github-actions-captain-upgrade/compare/v1.1.0...v1.1.1) (2026-12-21)


### Documentation

* record that renovate prs run no ci by choice ([#15](https://github.com/GlueOps/github-actions-captain-upgrade/issues/15)) ([fb9c73d](https://github.com/GlueOps/github-actions-captain-upgrade/commit/fb9c73de05ebee58e6a8a3b335a0338af8cc64c3))

## [1.1.0](https://github.com/GlueOps/github-actions-captain-upgrade/compare/v1.0.0...v1.1.0) (2026-12-21)


### Features

* pick the cluster type in the run form, with no default ([#13](https://github.com/GlueOps/github-actions-captain-upgrade/issues/13)) ([9ca811e](https://github.com/GlueOps/github-actions-captain-upgrade/commit/9ca811eee0b65a0137fe48d9dfcda13d50fa8f27))

## 1.0.0 (2026-12-21)


### Features

* add the captain upgrade reusable workflow ([#1](https://github.com/GlueOps/github-actions-captain-upgrade/issues/1)) ([c73e11b](https://github.com/GlueOps/github-actions-captain-upgrade/commit/c73e11bb86815f521a800b574c4295f62b1ce3d9))


### Bug Fixes

* **ci:** request only the permissions the release app is installed with ([#2](https://github.com/GlueOps/github-actions-captain-upgrade/issues/2)) ([b328f45](https://github.com/GlueOps/github-actions-captain-upgrade/commit/b328f454df3a9378fbe4e243c93fc859be9a1934))


### Miscellaneous Chores

* align release-please with the GlueOps skills templates ([#4](https://github.com/GlueOps/github-actions-captain-upgrade/issues/4)) ([ac287ff](https://github.com/GlueOps/github-actions-captain-upgrade/commit/ac287ff7f5b23d9dbdcd06d5e8ba2481be268354))
