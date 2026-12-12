---- MODULE Partial ----
EXTENDS Naturals
VARIABLES
  \* @type: Int;
  x,
  y
Init == x = 0 /\ y = 0
Next == x' = x /\ y' = y
====
