---- MODULE TypeError ----
EXTENDS Naturals
VARIABLE
  \* @type: Int;
  x
Init == x = 0
Next == x' = x + TRUE
====
