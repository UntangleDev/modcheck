# Run with: mix run bench/throughput_bench.exs
#
# Benchmarks:
#   1. Batch throughput (10,000 mixed UK accounts, single-core vs multi-scheduler concurrent)
#   2. Vocalink table load/parse/compile cost (VALACDOS.txt + SCSUBTAB.txt)

# Warm up persistent_term cache
_ = Modcheck.Table.default()

sample_accounts = [
  {"08-99-99", "66374958"},
  {"20-29-59", "63748472"},
  {"93-86-00", "42368003"},
  {"20-09-15", "41011166"},
  {"18-00-02", "00000199"},
  {"82-00-00", "73688637"},
  {"30-90-70", "12345668"},
  {"07-44-56", "11104102"},
  {"00-00-00", "12345678"},
  {"10-79-99", "88837493"}
]

batch_10k =
  sample_accounts
  |> Stream.cycle()
  |> Enum.take(10_000)

schedulers = System.schedulers_online()
chunk_size = max(1, div(length(batch_10k), schedulers))
chunks = Enum.chunk_every(batch_10k, chunk_size)

IO.puts("\n=== Batch Throughput (10,000 mixed checks; #{schedulers} schedulers online) ===\n")

Benchee.run(
  %{
    "10k valid?/2 - sequential (1 proc)" => fn ->
      Enum.each(batch_10k, fn {sc, acct} -> Modcheck.valid?(sc, acct) end)
    end,
    "10k valid?/2 - concurrent (#{schedulers} tasks)" => fn ->
      chunks
      |> Task.async_stream(
        fn chunk ->
          Enum.each(chunk, fn {sc, acct} -> Modcheck.valid?(sc, acct) end)
        end,
        max_concurrency: schedulers,
        ordered: false
      )
      |> Stream.run()
    end,
    "10k check/2 - sequential (1 proc)" => fn ->
      Enum.each(batch_10k, fn {sc, acct} -> Modcheck.check(sc, acct) end)
    end
  },
  warmup: 1,
  time: 3,
  print: [fast_warning: false]
)

IO.puts("\n=== Table Load / Parse / Compile Cost ===\n")

valacdos_content = File.read!(Path.join(Modcheck.Table.bundled_dir(), "valacdos.txt"))
scsubtab_content = File.read!(Path.join(Modcheck.Table.bundled_dir(), "scsubtab.txt"))

Benchee.run(
  %{
    "Table.load/0 (disk read + parse + build)" => fn ->
      {:ok, _} = Modcheck.Table.load()
    end,
    "Table.load/1 (in-memory parse + build)" => fn ->
      {:ok, _} =
        Modcheck.Table.load(
          valacdos_content: valacdos_content,
          scsubtab_content: scsubtab_content
        )
    end
  },
  warmup: 1,
  time: 3,
  memory_time: 1,
  print: [fast_warning: false]
)
