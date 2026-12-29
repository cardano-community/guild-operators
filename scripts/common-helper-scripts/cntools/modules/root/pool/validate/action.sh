#!/usr/bin/env bash
# CNTools read-only pool file validation action. Functions only.

cntools_action_main() {
  cntools_pool_action_validate
}

cntools_action_cleanup() {
  cntools_transaction_cleanup
}
