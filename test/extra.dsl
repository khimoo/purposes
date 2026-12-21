extra(m) <= { desktop(m), nixos.test.log(m) has "extra" }
select { extra(box), audio(box), mixer(box) }
