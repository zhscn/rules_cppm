"""Run the Buck2 integration suite or select individual Project.test_* cases."""

import unittest

from cases.checks import Checks
from cases.configuration import Configuration
from cases.dependencies import Dependencies
from cases.incremental import Incremental
from cases.interop import Interop
from cases.linking import Linking
from cases.modules import Modules
from cases.recipes import Recipes
from workspace import Workspace


class Project(
    Checks,
    Configuration,
    Dependencies,
    Incremental,
    Interop,
    Linking,
    Modules,
    Recipes,
    Workspace,
):
    """Each case builds an isolated consumer of the rule cell."""


if __name__ == "__main__":
    unittest.main(verbosity=2)
