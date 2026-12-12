---- MODULE Inc ----
EXTENDS Naturals
(* --algorithm Inc {
  variables x = 0;
  process (P \in 1..2)
  variables y = 0; {
    a: y := x;
    b: x := y + 1;
  }
} *)
\* BEGIN TRANSLATION
\* END TRANSLATION
Bound == x <= 2
====
