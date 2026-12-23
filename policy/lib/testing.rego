# Builders for small, plan-shaped test inputs. Used only by *_test.rego files.
package lib.testing

import rego.v1

# One resource change, shaped like an entry in `terraform show -json` resource_changes.
change(type, name, after) := {
	"address": sprintf("module.test.%s.%s", [type, name]),
	"mode": "managed",
	"type": type,
	"name": name,
	"change": {"actions": ["create"], "after": after, "after_unknown": {}},
}

# Same, with some attributes marked as unknown until apply.
change_with_unknown(type, name, after, after_unknown) := object.union(
	change(type, name, after),
	{"change": {"actions": ["create"], "after": after, "after_unknown": after_unknown}},
)

plan(changes) := {"format_version": "1.2", "resource_changes": changes}

# Tags the provider's default_tags would add.
default_tags := {"Project": "aegis", "Environment": "dev", "ManagedBy": "terraform"}
