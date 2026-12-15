// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// The errors below are produced by the parser, but we check
// them here for consistency with the types2 tests.

module p

import ; // ERROR "missing import path"
import "" // ERROR "invalid import path (empty string)"
import
let mutable /* ERROR "missing import path" */ _: integer
import .; // ERROR "missing import path"
import 'x' // ERROR "import path must be a string"
let mutable _: integer
import /* ERROR "imports must appear before other declarations" */ math as _

// Don't repeat previous error for each immediately following import ...
import . // ERROR "missing import path"
import fmt
import . // ERROR "missing import path"

// ... but remind with error again if we start a new import section after
// other declarations
let mutable _ = fmt::println
import /* ERROR "imports must appear before other declarations" */ math as _
import math as _
