import Lake
open Lake DSL

package "RscProof" where
  version := v!"0.1.0"

@[default_target]
lean_lib «RscProof» where
  -- add library configuration options here
