defmodule Buckets.Adapters.AzureBlob.SASTest do
  use ExUnit.Case, async: true

  alias Buckets.Adapters.AzureBlob.SAS

  # This is the key of the storage emulator Azurite, which is published by Microsoft.
  @config [
    bucket: "ex-buckets-test",
    account_name: "devstoreaccount1",
    account_key:
      "Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==",
    endpoint_url: "http://127.0.0.1:10000/devstoreaccount1"
  ]

  @expires_at ~U[2030-01-01 00:00:00Z]

  # The expected queries were made by generateBlobSASQueryParameters of @azure/storage-blob
  # 12.34.0 with version 2020-12-06, and both signatures contain a "+".
  test "signs a read of a blob" do
    assert SAS.sign_url(@config, "test/objects/simple.pdf", "r", @expires_at) ==
             "http://127.0.0.1:10000/devstoreaccount1/ex-buckets-test/test/objects/simple.pdf?" <>
               "sv=2020-12-06&se=2030-01-01T00%3A00%3A00Z&sr=b&sp=r" <>
               "&sig=RbNrc%2BNlxRhgJ0SaiSmYThfFfdeZ3IdUADL9mlz8wKQ%3D"
  end

  test "signs the name of a blob as it is, and encodes it in the URL" do
    assert SAS.sign_url(@config, "test/objects/日本語 a+b%20?#&.pdf", "cw", @expires_at) ==
             "http://127.0.0.1:10000/devstoreaccount1/ex-buckets-test/test/objects/" <>
               "%E6%97%A5%E6%9C%AC%E8%AA%9E%20a%2Bb%2520%3F%23%26.pdf?" <>
               "sv=2020-12-06&se=2030-01-01T00%3A00%3A00Z&sr=b&sp=cw" <>
               "&sig=ksjOPXeDN9mHSxFFru2Oe5vw4Uws6RfC%2BsBU3vjqWiM%3D"
  end

  test "accepts an account key with a trailing newline, as read from a file" do
    config = Keyword.update!(@config, :account_key, &(&1 <> "\n"))

    assert SAS.sign_url(config, "test/objects/simple.pdf", "r", @expires_at) ==
             SAS.sign_url(@config, "test/objects/simple.pdf", "r", @expires_at)
  end

  test "drops the fraction of the expiry" do
    assert SAS.sign_url(@config, "test/objects/simple.pdf", "r", ~U[2030-01-01 00:00:00.999999Z]) ==
             SAS.sign_url(@config, "test/objects/simple.pdf", "r", @expires_at)
  end

  test "accepts an endpoint with a trailing slash" do
    config =
      Keyword.put(@config, :endpoint_url, "https://devstoreaccount1.blob.core.windows.net/")

    assert SAS.sign_url(config, "simple.pdf", "r", @expires_at) =~
             "https://devstoreaccount1.blob.core.windows.net/ex-buckets-test/simple.pdf?"
  end

  test "uses the endpoint of the account by default" do
    config = @config |> Keyword.delete(:endpoint_url) |> Keyword.put(:account_name, "myaccount")

    assert SAS.sign_url(config, "simple.pdf", "r", @expires_at) =~
             "https://myaccount.blob.core.windows.net/ex-buckets-test/simple.pdf?"
  end
end
