require "pagy"

# Handle out-of-range ?page= params (stale links, hand-edited URLs) by
# clamping to the last page instead of raising Pagy::OverflowError -> 500.
require "pagy/extras/overflow"
Pagy::DEFAULT[:overflow] = :last_page

# Sane default page size for the remedies/prescriptions index grids.
Pagy::DEFAULT[:limit] = 24

Pagy::DEFAULT.freeze
