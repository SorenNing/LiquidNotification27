.PHONY: check syntax

check:
	python3 tests/test_contracts.py
	python3 tests/test_lighting_gain.py
	python3 tests/test_hierarchy_scope.py
	python3 tests/test_backend_surface.py

syntax:
	python3 tools/check-syntax.py
