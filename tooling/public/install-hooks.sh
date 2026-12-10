#!/bin/sh
# Install the pre-commit hook: every commit runs tooling/public/check_public.py --staged (no OCR, fast) and is refused
# if a staged file holds a binary, a private value or a forbidden string. Run the full check (with OCR) before a push.
R=$(git rev-parse --show-toplevel) || exit 1
printf '#!/bin/sh\nNO_OCR=1 python3 -I "%s/tooling/public/check_public.py" --staged || { echo "commit refused by check_public.py"; exit 1; }\n' "$R" > "$R/.git/hooks/pre-commit"
chmod +x "$R/.git/hooks/pre-commit" && echo "pre-commit hook installed"
