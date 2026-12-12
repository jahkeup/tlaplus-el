---- MODULE Transfer ----
(* A PlusCal algorithm: translate it with C-c C-p, then check it. *)
EXTENDS Naturals, TLC

(* --algorithm Transfer
variables alice = 10, bob = 10, money \in 1..20;
begin
    Withdraw:
        alice := alice - money;
    Deposit:
        bob := bob + money;
end algorithm; *)
\* BEGIN TRANSLATION
\* END TRANSLATION

\* Fails: money can exceed alice's balance.
NoOverdraft == alice >= 0
====
