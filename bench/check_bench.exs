# Run with: mix run bench/check_bench.exs
#
# Benchmarks single-call latency and memory allocation across representative
# Modcheck workloads (using the cached :persistent_term Vocalink table).

# Warm up persistent_term cache before timing
table = Modcheck.Table.default()

Benchee.run(
  %{
    "valid?/2 - 1-rule MOD11 (raw)" => fn ->
      Modcheck.valid?("089999", "66374958")
    end,
    "valid?/2 - 1-rule MOD11 (formatted)" => fn ->
      Modcheck.valid?("08-99-99", "6637 4958")
    end,
    "check/2 - 1-rule MOD11 (raw)" => fn ->
      Modcheck.check("089999", "66374958")
    end,
    "check/2 - 2-rule MOD11+DBLAL" => fn ->
      Modcheck.check("202959", "63748472")
    end,
    "check/2 - Ex 5 (SCSUBTAB + 2 rules)" => fn ->
      Modcheck.check("938600", "42368003")
    end,
    "check/2 - Ex 6 (foreign currency)" => fn ->
      Modcheck.check("200915", "41011166")
    end,
    "check/2 - Ex 14 (Coutts 2-pass)" => fn ->
      Modcheck.check("180002", "00000199")
    end,
    "check/2 - unchecked sort code (miss)" => fn ->
      Modcheck.check("000000", "12345678")
    end,
    "Table.lookup/2 - binary search hit" => fn ->
      Modcheck.Table.lookup(table, "202959")
    end,
    "Normaliser.normalise/2 - formatted 8d" => fn ->
      Modcheck.Normaliser.normalise("08-99-99", "6637 4958")
    end
  },
  warmup: 1,
  time: 3,
  memory_time: 1,
  print: [fast_warning: false]
)
