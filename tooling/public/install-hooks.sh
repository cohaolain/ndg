#!/bin/sh
# Install the pre-commit hook: every commit runs tooling/public/check_public.py --staged (text checks only, fast) and
# is refused if a staged file holds a binary, a private value or a forbidden string. OCR is opt-in (OCR=1); run the
# full check with OCR=1 before a push to also read text inside images.
R=$(git rev-parse --show-toplevel) || exit 1
printf '#!/bin/sh\npython3 -I "%s/tooling/public/check_public.py" --staged || { echo "commit refused by check_public.py"; exit 1; }\n' "$R" > "$R/.git/hooks/pre-commit"
chmod +x "$R/.git/hooks/pre-commit" && echo "pre-commit hook installed"
