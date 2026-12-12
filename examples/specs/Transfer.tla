---- MODULE Transfer ----
(* A PlusCal algorithm.  It is translated already, so C-c C-c checks   *)
(* it straight away.  Then try the edit suggested below, retranslate   *)
(* with C-c C-p, and check again.                                       *)
EXTENDS Naturals, TLC

(* --algorithm Transfer
variables alice = 10, bob = 10, money \in 1..alice;
begin
    Withdraw:
        alice := alice - money;
    Deposit:
        bob := bob + money;
end algorithm; *)
\* BEGIN TRANSLATION
VARIABLES alice, bob, money, pc

vars == << alice, bob, money, pc >>

Init == (* Global variables *)
        /\ alice = 10
        /\ bob = 10
        /\ money \in 1..alice
        /\ pc = "Withdraw"

Withdraw == /\ pc = "Withdraw"
            /\ alice' = alice - money
            /\ pc' = "Deposit"
            /\ UNCHANGED << bob, money >>

Deposit == /\ pc = "Deposit"
           /\ bob' = bob + money
           /\ pc' = "Done"
           /\ UNCHANGED << alice, money >>

(* Allow infinite stuttering to prevent deadlock on termination. *)
Terminating == pc = "Done" /\ UNCHANGED vars

Next == Withdraw \/ Deposit
           \/ Terminating

Spec == Init /\ [][Next]_vars

Termination == <>(pc = "Done")

\* END TRANSLATION

\* Holds, because money never exceeds alice's balance.  Change 1..alice
\* to 1..20 above to let a transfer overdraw.
NoOverdraft == alice >= 0
====
