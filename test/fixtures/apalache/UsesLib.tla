---- MODULE UsesLib ----
EXTENDS LibMod
VARIABLE
  \* @type: Int;
  x
Init == x = 0
Next == x < Limit /\ x' = x + 1
Spec == Init /\ [][Next]_x
InRange == x \in 0..Limit
====
