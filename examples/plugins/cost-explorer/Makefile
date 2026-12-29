.PHONY: package test lint fmt build clean

CARGO_TARGET_DIR ?= /tmp/cost-explorer-target

package:
	@chmod +x package.sh
	@./package.sh

test:
	CARGO_TARGET_DIR=$(CARGO_TARGET_DIR) cargo test --manifest-path backend/Cargo.toml

lint:
	CARGO_TARGET_DIR=$(CARGO_TARGET_DIR) cargo clippy --manifest-path backend/Cargo.toml --all-targets -- -D warnings

fmt:
	cargo fmt --manifest-path backend/Cargo.toml --check

build:
	CARGO_TARGET_DIR=$(CARGO_TARGET_DIR) cargo build --manifest-path backend/Cargo.toml --release

clean:
	rm -f cost-explorer-*.tgz cost-explorer-*.tgz.sha256
