# by an operator, positioned at a portal end; two calls with one name make a pair
$execute unless data storage numcraft:portal pairs.$(name).a run return run function numcraft:portal/set_end {name:"$(name)",end:"a",other:"b"}
$function numcraft:portal/set_end {name:"$(name)",end:"b",other:"a"}
