// The version Settings names (docs/specs/setup.md R25). `python tools/delia.py check` keeps package.json at Cargo.toml's.
import app from "../../../package.json" with { type: "json" };

export const version: string = app.version;
